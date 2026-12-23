# src/mmm_pipeline/data_prep.py
from typing import Any, Dict, Optional
import os
import tempfile
import logging

import pandas as pd
import boto3

from job_framework.mmm_pipeline.base import PipelineStep, StepResult, get_logger


class DataPrepStep(PipelineStep):
    """
    Data preparation step for MMM pipeline.

    Expected config keys:
      - sql_path: path to local SQL file (string)
      - s3_unload_path: optional S3 prefix where SQL reader unloads results (string)
      - sql_creds: optional connection params passed to SQL reader (dict) OR
                   you can inject a `reader` object when testing
      - mapping_xlsx: path to the excel mapping file (local path string)
      - output_s3: destination parquet path e.g. s3://bucket/path/train_v4.parquet
      - min_calendar_year: integer, default 2023
    """

    def __init__(self, config: Dict[str, Any], reader: Optional[Any] = None):
        super().__init__(config)
        # allow injection of a SQL reader for easier testing
        self._reader = reader
        self.s3_client = boto3.client("s3")
        self.logger = get_logger(self.__class__.__name__)

    @classmethod
    def from_config(cls, config: Dict[str, Any]):
        return cls(config)

    # ----- helpers (small, testable) -----
    def _get_config(self, key: str, default=None):
        return self.config.get(key, default)

    def _run_sql_reader(self, sql_path: str, s3_unload_path: Optional[str], sql_creds: Optional[Dict[str, Any]]):
        """
        Uses an injected reader if provided; otherwise attempts to instantiate
        a SQLReader available in the environment.
        The reader is expected to expose read() -> pd.DataFrame
        """
        if self._reader:
            self.logger.info("Using injected SQL reader")
            return self._reader.read()

        # Try to import SQLReader from the typical module where it lives.
        try:
            # If you have a custom SQLReader in your project, adjust import path accordingly.
            
                from job_framework.mmm_pipeline.readers import SQLReader  # noqa: E402
        except Exception:
            # Try an alternative import path; if missing, raise with helpful message
            try:
                from job_framework.mmm_pipeline.readers import SQLReader

                # from your_project.sql_reader import SQLReader  # noqa: E402
            except Exception as exc:
                raise ImportError(
                    "SQLReader class not found on PYTHONPATH. "
                    "Inject a reader when testing or add the SQLReader to the container. "
                    "Original error: " + str(exc)
                )

        reader = SQLReader(sql_path=sql_path, s3_unload_path=s3_unload_path, sql_creds=sql_creds)
        return reader.read()

    def _load_mapping(self, mapping_path: str) -> pd.DataFrame:
        self.logger.info("Loading mapping excel: %s", mapping_path)
        # read final lookup sheet
        df_map = pd.read_excel(mapping_path, sheet_name="Final_Lookup")
        cols = ["Channel", "Funnel_Type", "Sub_Channel", "Final Group", "Exposure Metric"]
        # keep only expected columns if present
        present = [c for c in cols if c in df_map.columns]
        df_map = df_map[present].copy()
        # rename if columns exist
        rename_map = {
            "Sub_Channel": "sub_channel_name",
            "Channel": "channel_name",
            "Final Group": "final_group",
            "Exposure Metric": "exp_metrics",
            "Funnel_Type": "funnel_type",
        }
        df_map.rename(columns={k: v for k, v in rename_map.items() if k in df_map.columns}, inplace=True)
        df_map["final_group"] = df_map["final_group"].replace("WeChat LF", "Wechat LF")
        # normalize channel name
        df_map["channel_name"] = df_map["channel_name"].replace("E_commerce Campaign", "Ecommerce Campaign")
        # normalize funnel_type
        if "funnel_type" in df_map.columns:
            df_map["funnel_type"] = df_map["funnel_type"].replace(
                {
                    "Lower Funnel": "lower_funnel",
                    "Middle Funnel": "middle_funnel",
                    "Upper  Funnel": "upper_funnel",
                    "Upper per Funnel": "upper_funnel",
                }
            )
        return df_map

    def _apply_translations(self, df: pd.DataFrame) -> pd.DataFrame:
        # channel translations from notebook
        channel_translations = {
            "小红书": "Red",
            "抖音": "Douyin",
            "微信视频号": "WeChat Channels",
            "微博": "Weibo",
            "Netease\xa0Cloud Music\u200b": "NeteaseÂ\xa0Cloud Musicâ€‹",
            "QQ Music\u200b": "QQ Musicâ€‹",
            "Sharp OTT\u200b": "Sharp OTTâ€‹",
        }
        if "sub_channel_name" in df.columns:
            df["sub_channel_name"] = df["sub_channel_name"].apply(lambda x: channel_translations.get(x, x))
        return df

    def _normalize_exp_metrics(self, series: pd.Series) -> pd.Series:
        s = series.fillna("").astype(str).str.lower()
        s = s.replace("revenue", "revenue_usd")
        return s

    def _explode_and_pivot(self, df: pd.DataFrame, min_calendar_year: int = 2023) -> pd.DataFrame:
        """
        Converts rows that have `exp_metrics` into pivoted group_metric columns, keeping cost_usd always.
        Mirrors the `doing()` function in the notebook.
        """
        df = df.copy()
        # filter by calendar_year if present
        if "calendar_year" in df.columns:
            df = df[df["calendar_year"] >= min_calendar_year]

        conditional_metrics = ["clicks", "visits", "impressions", "revenue_usd"]
        always_include = ["cost_usd"]
        all_metrics = always_include + conditional_metrics

        # ensure exp_metrics column exists and is a list
        df["exp_metrics"] = df.get("exp_metrics", "").fillna("").astype(str).str.split(",")
        # Melt
        id_vars = [c for c in ["week_index", "brand", "final_group", "exp_metrics"] if c in df.columns]
        df_melted = df.melt(
            id_vars=id_vars,
            value_vars=[c for c in all_metrics if c in df.columns],
            var_name="metric",
            value_name="value",
        )

        # keep rows where metric is in exp_metrics OR always_include
        def keep_row(row):
            if row["metric"] in always_include:
                return True
            # row['exp_metrics'] could be list-like
            try:
                return row["metric"] in row["exp_metrics"]
            except Exception:
                return False

        df_melted = df_melted[df_melted.apply(keep_row, axis=1)]
        df_melted = df_melted[df_melted["final_group"].notna()]  # no more nan_cost_usd

        # create group_metric
        if "final_group" in df_melted.columns:
            df_melted["group_metric"] = df_melted["final_group"].astype(str) + "_" + df_melted["metric"].astype(str)
        else:
            df_melted["group_metric"] = df_melted["metric"].astype(str)

        # pivot
        pivoted_metrics = (
            df_melted.pivot_table(index=["week_index", "brand"], columns="group_metric", values="value", aggfunc="sum")
            .reset_index()
            .rename_axis(None, axis=1)
        )

        # base cols: take first occurrence per week_index for the remaining base columns
        exclude_cols = ["final_group", "exp_metrics"] + [c for c in all_metrics if c in df.columns]
        base_cols = [col for col in df.columns if col not in exclude_cols]
        if "week_index" in base_cols:
            base_df = df[base_cols].drop_duplicates(subset=["week_index", "brand"])
        else:
            # if week_index not present, just use pivot table
            return pivoted_metrics

        merged = pd.merge(base_df, pivoted_metrics, on=["week_index", "brand"], how="left")
        return merged

    def _write_parquet_to_s3(self, df: pd.DataFrame, s3_path: str) -> None:
        """
        Writes DataFrame to a temporary parquet file and uploads to s3://bucket/key
        """
        # parse s3 path
        if not s3_path.startswith("s3://"):
            # try local write
            self.logger.info("Writing parquet to local path: %s", s3_path)
            df.to_parquet(s3_path, index=False)
            return

        # write locally then upload
        with tempfile.NamedTemporaryFile(suffix=".parquet", delete=False) as tmp:
            tmp_local = tmp.name
        try:
            self.logger.info("Writing temporary parquet to %s", tmp_local)
            df.to_parquet(tmp_local, index=False)
            s3_no_prefix = s3_path.replace("s3://", "")
            bucket, key = s3_no_prefix.split("/", 1)
            self.logger.info("Uploading to s3 bucket=%s key=%s", bucket, key)
            self.s3_client.upload_file(tmp_local, bucket, key)
        finally:
            try:
                os.remove(tmp_local)
            except Exception:
                pass

    # ----- main runner -----
    def run(self) -> StepResult:
        """
        Execute the data prep:
          - read from SQL via SQLReader (or injected reader)
          - apply translations & mapping
          - explode/pivot exposure metrics
          - write final parquet to output_s3
        """
        self.logger.info("Starting DataPrepStep")
        sql_path = self._get_config("sql_path")
        s3_unload_path = self._get_config("s3_unload_path")
        sql_creds = self._get_config("sql_creds", None)
        mapping_xlsx = self._get_config("mapping_xlsx", "./raw_data/China_Media_Data_Summary_revised.xlsm")
        output_s3 = self._get_config("output_s3")
        min_calendar_year = int(self._get_config("min_calendar_year", 2023))

        if sql_path is None and not self._reader:
            raise ValueError("sql_path must be provided in config or a reader must be injected for testing.")

        # 1. read
        try:
            self.logger.info("Running SQL reader with sql_path=%s", sql_path)
            df = self._run_sql_reader(sql_path=sql_path, s3_unload_path=s3_unload_path, sql_creds=sql_creds)
            if not isinstance(df, pd.DataFrame):
                raise TypeError("SQL reader returned non-DataFrame type: %s" % type(df))
            self.logger.info("SQL read finished, rows=%d cols=%d", df.shape[0], df.shape[1])
        except Exception as exc:
            self.logger.exception("Failed to read SQL data: %s", exc)
            raise

        # 2. mapping & transforms
        try:
            df = self._apply_translations(df)
            mappings = self._load_mapping(mapping_xlsx)
            # merge on funnel_type, channel_name, sub_channel_name if present in both sides
            merge_on = [c for c in ["funnel_type", "channel_name", "sub_channel_name"] if c in df.columns and c in mappings.columns]
            if merge_on:
                self.logger.info("Merging df with mappings on %s", merge_on)
                keys = ["_" + c for c in merge_on]
                for c in merge_on:  # compare names ignoring case, spaces and hidden characters
                    for t in (df, mappings):
                        t["_" + c] = t[c].fillna("").astype(str).str.replace(r"[^A-Za-z0-9]", "", regex=True).str.lower()
                mappings = mappings.drop(columns=merge_on).drop_duplicates(subset=keys)
                final_df = pd.merge(left=df, right=mappings, how="left", on=keys).drop(columns=keys)
                unmapped = final_df[final_df["final_group"].isna()][merge_on].dropna(how="all").drop_duplicates()
                if len(unmapped):
                    self.logger.warning("Channels missing from Final_Lookup:\n%s", unmapped.to_string(index=False))
            else:
                # fallback: attach mapping as-is if merge keys not found
                self.logger.warning("Merge keys not found or incomplete; skipping merge and proceeding with original df")
                final_df = df.copy()

            if "exp_metrics" in final_df.columns:
                final_df["exp_metrics"] = self._normalize_exp_metrics(final_df["exp_metrics"])
            else:
                final_df["exp_metrics"] = ""

        except Exception as exc:
            self.logger.exception("Failed during mapping/transform: %s", exc)
            raise

        # 3. explode + pivot
        try:
            self.logger.info("Exploding & pivoting metrics")
            result = self._explode_and_pivot(final_df, min_calendar_year=min_calendar_year)
            self.logger.info("Result shape after pivot: %s", result.shape)
        except Exception as exc:
            self.logger.exception("Failed during explode/pivot: %s", exc)
            raise

        # 4. write to S3 (or local)
        if output_s3 is None:
            # default local output for quick runs
            output_s3 = self._get_config("output_local_path", "/opt/ml/processing/output/train_v4.parquet")
            self.logger.warning("No output_s3 configured - writing to local path %s", output_s3)

        try:
            self._write_parquet_to_s3(result, output_s3)
            self.logger.info("Wrote output to %s", output_s3)
        except Exception as exc:
            self.logger.exception("Failed writing output: %s", exc)
            raise

        artifacts = {"train_s3": output_s3}
        self.logger.info("DataPrepStep completed successfully")
        return StepResult(success=True, artifacts=artifacts)
