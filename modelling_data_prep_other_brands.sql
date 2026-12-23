-- fact tables:
--     1.fact_supply_chain - done
--     2.fact_brn - done -- adr 
--     3.fact_macro - done
--     4.fact_transient_rev_ratio - done
--     5.fact_global_ota_spend - done
--     6.fact_str_comp - done
--     7.fact_spend - per sub channel wise - done
    
-- dim tables:
--     1.dim_indicator - done
--     2.dim_holidays - done- flag
--     3.dim_time - done
--     4.dim_geo - done
--     5.dim_channel - done
--     6.dim_campaign - done

-- TO-DO: 
--     add geo key filter on all  - done
-- final query - done


with time_table as (
    select distinct 
    t.week_index,
    t.date,
    t.calendar_year,
    t.time_period

    from c360_sandbox.pt_mmm_dim_time t
    where
      t.date <= (
        select
          max(t.date)
        from
          c360_sandbox.pt_mmm_fact_spend s
        left join c360_sandbox.pt_mmm_dim_time t
        on s.week_index = t.week_index 
        where s.geo_key = 1
      )
    )
    
, calendar AS (
  SELECT
    t.week_index,
    t.date AS week_start,
    t.calendar_year,
    COUNT(CASE WHEN h.impact > 0 THEN h.date END) AS holiday_count,
    CASE 
    WHEN COUNT(CASE WHEN h.impact > 0 THEN h.date END) > 0 THEN 1
    ELSE 0
  END AS holiday_flag
  FROM time_table t
  LEFT JOIN c360_sandbox.pt_mmm_dim_holidays h
    ON t.week_index = h.week_index AND h.geo_key = 1
  GROUP BY 1,2,3
)
    
, brand_map AS (
  SELECT DISTINCT
    brand_nm,
    CASE
      WHEN brand_nm IN ('Hilton', 'Hilton Hotels & Resorts') THEN 'Hilton'
      WHEN brand_nm IN ('Hilton Garden Inn')                 THEN 'HGI'
      WHEN brand_nm IN ('DoubleTree', 'DoubleTree by Hilton') THEN 'Double Tree'
      ELSE 'All_Others'
    END AS brand
  FROM c360_sandbox.pt_mmm_fact_brn
  WHERE geo_key = 1 and brand_nm not in ('Hampton', 'Home2 Suites by Hilton')
)
, brn AS (
  SELECT
    week_index,
    m.brand AS brand_nm,
    SUM(booked_room_night)  AS tot_room_nights,
    SUM(room_revenue_usd)    AS tot_room_revenue,
    SUM(room_revenue_usd) / NULLIF(SUM(booked_room_night), 0) AS tot_adr
  FROM c360_sandbox.pt_mmm_fact_brn JOIN brand_map m USING(brand_nm)
  where geo_key = 1
  GROUP BY 1, 2
)
    
, supply AS (
  SELECT
    week_index,
    m.brand AS brand_nm,
    SUM(capacity)    AS tot_capacity,
    SUM(avail_rooms) AS tot_avail_rooms
  FROM c360_sandbox.pt_mmm_fact_supply_chain JOIN brand_map m USING(brand_nm)
  where geo_key = 1
  GROUP BY 1, 2
)
    
-- , ota AS (
--   SELECT
--     g.week_index,
--     --g.funnel_type,
--     --g.channel_key,
--     SUM(g.clicks) AS ota_clicks,
--     SUM(g.cost_usd * trr.china_rev_ratio) AS ota_cost_weighted
--   FROM c360_sandbox.pt_mmm_fact_global_ota_spend g
--   JOIN c360_sandbox.pt_mmm_fact_transient_rev_ratio trr
--     ON g.week_index = trr.week_index
--   GROUP BY g.week_index
-- )

, ota AS (
  SELECT
    week_index,
    --g.funnel_type,
    --g.channel_key,
    SUM(clicks) AS ota_clicks,
    SUM(cost_usd * 0.73) AS ota_cost_weighted
  FROM c360_sandbox.pt_mmm_fact_global_ota_spend 
  GROUP BY week_index
)
    
, spend_channel AS (
  SELECT
    s.week_index,
    ch.funnel_type,
    ch.channel_name,
    ch.sub_channel_name,

    SUM(s.cost_usd)     AS cost_usd,
    SUM(s.revenue_usd)  AS revenue_usd,
    SUM(s.room_nights)  AS room_nights,
    SUM(s.impressions)  AS impressions,
    SUM(s.clicks)       AS clicks,
    SUM(s.views)  AS views,
    SUM(s.grps)  AS grps,
    SUM(s.visits)  AS visits,
    SUM(s.reservations)  AS reservations,
    SUM(s.engagements)  AS engagements,
    AVG(s.roas)         AS roas

  FROM c360_sandbox.pt_mmm_fact_spend s
  JOIN c360_sandbox.pt_mmm_dim_channel ch
    ON s.channel_key = ch.channel_key
  
  where ch.geo_key = 1 and s.geo_key = 1
    and s.run_date = (select max(run_date) from c360_sandbox.pt_mmm_fact_spend where geo_key = 1)
  GROUP BY 1,2,3,4
)

-- , spend_wide AS (
--   SELECT
--     week_index,

--     -- cost per platform
--     MAX(total_cost_usd)    FILTER (WHERE channel_name = 'Local_OTA')   AS cost_local_ota,
--     MAX(total_cost_usd)    FILTER (WHERE channel_name = 'Performance Marketing') AS cost_pe,
--     MAX(total_cost_usd)    FILTER (WHERE channel_name = 'Ecommerce Media')   AS cost_ecom_media,
--     MAX(total_cost_usd)    FILTER (WHERE channel_name = 'Brand_and_Enterprise_Marketing')   AS cost_bem,

--     -- revenue per platform
--     MAX(revenue_usd)    FILTER (WHERE channel_name = 'Local_OTA')   AS rev_local_ota,
--     MAX(revenue_usd)    FILTER (WHERE channel_name = 'Performance Marketing') AS rev_pe,
--     MAX(revenue_usd)    FILTER (WHERE channel_name = 'Ecommerce Media')   AS rev_ecom_media,
--     MAX(revenue_usd)    FILTER (WHERE channel_name = 'Brand_and_Enterprise_Marketing')   AS rev_bem,

--     -- clicks per platform
--     MAX(total_clicks)    FILTER (WHERE channel_name = 'Local_OTA')   AS clicks_local_ota,
--     MAX(total_clicks)    FILTER (WHERE channel_name = 'Performance Marketing') AS clicks_pe,
--     MAX(total_clicks)    FILTER (WHERE channel_name = 'Ecommerce Media')   AS clicks_ecom_media,
--     MAX(total_clicks)    FILTER (WHERE channel_name = 'Brand_and_Enterprise_Marketing')   AS clicks_bem,

--     -- impressions per platform
--     MAX(total_impressions)    FILTER (WHERE channel_name = 'Local_OTA')   AS impressions_local_ota,
--     MAX(total_impressions)    FILTER (WHERE channel_name = 'Performance Marketing') AS impressions_pe,
--     MAX(total_impressions)    FILTER (WHERE channel_name = 'Ecommerce Media')   AS impressions_ecom_media,
--     MAX(total_impressions)    FILTER (WHERE channel_name = 'Brand_and_Enterprise_Marketing')   AS impressions_bem
    
--     -- â€¦ add each platform we have

--   FROM c360_sandbox.pt_mmm_spend_channel
--   GROUP BY week_index
-- )
-- JOIN c360_sandbox.pt_mmm_dim_indicator i USING(indicator_key)
    
, macro_expanded AS (
  SELECT
    t.week_index,
    i.indicator_code,
    i.indicator_key,
    m.value
  FROM c360_sandbox.pt_mmm_fact_macro m
  JOIN (select distinct * from c360_sandbox.pt_mmm_dim_indicator) i USING(indicator_key)
  JOIN time_table t
    ON m.calendar_year = t.calendar_year
   AND (
     m.time_period = t.time_period  -- match quarterly
     OR m.time_period = 'ANNUAL'    -- fill all weeks in the year for ANNUAL
   )
  WHERE m.geo_key = 1
)
, macro_wide AS (
  SELECT
    week_index,
    MAX(CASE WHEN indicator_key = 1 THEN value END) AS cpi,
    MAX(CASE WHEN indicator_key = 5 THEN value END) AS gdp,
    MAX(CASE WHEN indicator_key = 13 THEN value END) AS domestic_gas_price,
    MAX(CASE WHEN indicator_key = 17 THEN value END) AS comsumer_spend
    --MAX(value)  FILTER (WHERE indicator_key = 1) AS cpi,
    --MAX(value)  FILTER (WHERE indicator_key = 5) AS gdp
    /* for each indicator you need */
  FROM macro_expanded
  GROUP BY 1
)
    
, str_comp AS (
  SELECT
    CAST(week_index AS BIGINT) as week_index,
    m.brand AS brand_nm,
    SUM(hiltontysold) AS hiltontysold,
    SUM(hiltontyrev) AS hiltontyrev,
    SUM(comptysold_w) AS comptysold_w,
    SUM(comptyrev_w) AS comptyrev_w,
    AVG(adr_hilton) AS adr_hilton,
    AVG(adr_comp) AS adr_comp,
    AVG(competitive_price_index) AS comp_price_index
  FROM c360_sandbox.pt_mmm_fact_str_comp JOIN brand_map m USING(brand_nm)
  where geo_key = 1
  GROUP BY 1, 2
)
    
SELECT
  c.week_index,
  c.week_start,
  c.calendar_year,

  -- Holiday
  c.holiday_count,
  c.holiday_flag,

  -- Overall BRN 
  b.brand_nm as brand,
  b.tot_room_nights,
  b.tot_room_revenue,
  b.tot_adr,

  -- Supply Chain
  s.tot_capacity,
  s.tot_avail_rooms,

  -- OTA 
  o.ota_clicks,
  o.ota_cost_weighted,

  -- spend
    
  md.funnel_type,
  md.sub_channel_name,
  md.channel_name,    
  md.cost_usd,
  md.revenue_usd,
  md.room_nights,
  md.impressions,
  md.clicks,
  md.views,
  md.grps,
  md.visits,
  md.reservations,
  md.engagements,
  md.roas,
    
  -- md.cost_local_ota,
  -- md.cost_pe,
  -- md.cost_ecom_media,
  -- md.cost_bem,
    
  -- md.rev_local_ota,
  -- md.rev_pe,
  -- md.rev_ecom_media,
  -- md.rev_bem,
    
  -- md.clicks_local_ota,
  -- md.clicks_pe,
  -- md.clicks_ecom_media,
  -- md.clicks_bem,

  -- md.impressions_local_ota,
  -- md.impressions_pe,
  -- md.impressions_ecom_media,
  -- md.impressions_bem,
    
  -- Macro indicator
  mw.cpi,
  mw.gdp,
  mw.domestic_gas_price,
  mw.comsumer_spend,

  -- STR comp
  str.hiltontysold,
  str.hiltontyrev,
  str.comptysold_w,
  str.comptyrev_w,
  str.adr_hilton,
  str.adr_comp,
  str.comp_price_index

FROM calendar c

LEFT JOIN brn    b  USING(week_index)
LEFT JOIN supply s  USING(week_index, brand_nm)
LEFT JOIN ota    o  USING(week_index)
LEFT JOIN spend_channel  md USING(week_index)
LEFT JOIN macro_wide mw USING(week_index)
LEFT JOIN str_comp  str USING(week_index, brand_nm)
order by 1,2;



-- SELECT
-- t.week_index,
-- t.date AS week_start,
-- h.year,
-- COUNT(CASE WHEN h.impact > 0 THEN h.date END) AS holiday_count
-- FROM c360_sandbox.pt_mmm_dim_time t
-- LEFT JOIN c360_sandbox.pt_mmm_dim_holidays h
-- ON t.week_index = h.week_index
-- GROUP BY t.week_index, t.date, h.year;