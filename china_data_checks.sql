-- CHECK 1: which brand names hold the real Hampton / Home2 room nights?
SELECT brand_nm, COUNT(DISTINCT week_index) AS weeks, SUM(booked_room_night) AS room_nights
FROM c360_sandbox.pt_mmm_fact_brn WHERE geo_key = 1
GROUP BY 1 ORDER BY 3 DESC;

-- CHECK 2: same question for supply (capacity is 0 in the train_set)
SELECT brand_nm, COUNT(DISTINCT week_index) AS weeks, SUM(capacity) AS capacity, SUM(avail_rooms) AS avail_rooms
FROM c360_sandbox.pt_mmm_fact_supply_chain WHERE geo_key = 1
GROUP BY 1 ORDER BY 3 DESC;

-- CHECK 3: channel keys used by more than one channel (this would copy spend into both funnels)
SELECT channel_key, COUNT(*) AS n_rows, MIN(funnel_type) AS funnel_1, MAX(funnel_type) AS funnel_2,
       MIN(sub_channel_name) AS sub_1, MAX(sub_channel_name) AS sub_2
FROM c360_sandbox.pt_mmm_dim_channel WHERE geo_key = 1
GROUP BY 1 HAVING COUNT(*) > 1 ORDER BY 1;

-- CHECK 4: spend and impressions by year for the channels this model uses, before any join to brands
SELECT LEFT(CAST(s.week_index AS VARCHAR), 4) AS yr, ch.funnel_type, ch.channel_name, ch.sub_channel_name,
       COUNT(*) AS n_rows, SUM(s.cost_usd) AS cost_usd, SUM(s.impressions) AS impressions
FROM c360_sandbox.pt_mmm_fact_spend s
JOIN c360_sandbox.pt_mmm_dim_channel ch ON s.channel_key = ch.channel_key AND ch.geo_key = 1
WHERE s.geo_key = 1 AND ch.channel_name IN ('Social', 'Brand_and_Enterprise_Marketing', 'Douyin Media Promo')
GROUP BY 1,2,3,4 ORDER BY 2,3,4,1;

-- CHECK 5: what is in the macro table for China? (the SQL expects keys 1, 5, 13, 17)
SELECT m.indicator_key, i.indicator_code, m.calendar_year, m.time_period, COUNT(*) AS n_rows, MIN(m.value) AS min_value, MAX(m.value) AS max_value
FROM c360_sandbox.pt_mmm_fact_macro m
LEFT JOIN (SELECT DISTINCT indicator_key, indicator_code FROM c360_sandbox.pt_mmm_dim_indicator) i USING(indicator_key)
WHERE m.geo_key = 1
GROUP BY 1,2,3,4 ORDER BY 1,3,4;
