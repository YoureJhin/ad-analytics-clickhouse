USE ad_analytics;

SELECT 'channels' AS table_name, count() AS rows_count FROM channels
UNION ALL
SELECT 'campaigns', count() FROM campaigns
UNION ALL
SELECT 'raw_ads_events', count() FROM raw_ads_events
UNION ALL
SELECT 'campaign_kpi', count() FROM campaign_kpi;

SELECT event_type, count() AS events_count
FROM raw_ads_events
GROUP BY event_type
ORDER BY event_type;

SELECT
    uniqExact(campaign_id) AS campaign_count,
    uniqExact(device) AS device_count,
    uniqExact(country) AS country_count,
    min(event_date) AS start_date,
    max(event_date) AS end_date
FROM raw_ads_events;

-- Сравнение общего числа исходных событий с агрегатами витрины.
SELECT
    (SELECT count() FROM raw_ads_events) AS source_events,
    (SELECT sum(impressions + clicks + conversions)
     FROM campaign_kpi) AS mart_events,
    source_events = mart_events AS counts_match;

-- Сравнение расходов и доходов между исходными событиями и витриной.
SELECT
    (SELECT sum(cost) FROM raw_ads_events) AS raw_spend,
    (SELECT sum(spend) FROM campaign_kpi) AS mart_spend,
    (SELECT sum(revenue) FROM raw_ads_events) AS raw_revenue,
    (SELECT sum(revenue) FROM campaign_kpi) AS mart_revenue;

-- Дубликаты ключа дневной витрины: результат должен быть пустым.
SELECT
    campaign_id, event_date, channel_id, count() AS rows_count
FROM campaign_kpi
GROUP BY campaign_id, event_date, channel_id
HAVING count() > 1;

-- Наличие пустых знаменателей для проверки граничных случаев.
SELECT
    countIf(impressions = 0) AS zero_impressions,
    countIf(clicks = 0) AS zero_clicks,
    countIf(conversions = 0) AS zero_conversions,
    countIf(spend = 0) AS zero_spend
FROM campaign_kpi;

-- Обязательные минимумы. throwIf останавливает скрипт при ошибке.
SELECT throwIf(
    (SELECT count() FROM channels) < 4
    OR (SELECT count() FROM campaigns) < 4
    OR (SELECT count() FROM raw_ads_events) < 10000
    OR (SELECT count() FROM campaign_kpi) = 0,
    'Validation failed: insufficient source data or empty KPI mart'
) AS minimum_counts_check;

SELECT throwIf(
    countIf(event_type = 'impression') = 0
    OR countIf(event_type = 'click') = 0
    OR countIf(event_type = 'conversion') = 0
    OR countIf(event_type NOT IN ('impression', 'click', 'conversion')) > 0
    OR uniqExact(device) < 2 OR uniqExact(country) < 2
    OR countIf(empty(device) OR empty(country)) > 0,
    'Validation failed: event types, devices or countries'
) AS event_values_check
FROM raw_ads_events;

-- MergeTree не обеспечивает уникальность: проверяем её явно.
SELECT throwIf(
    (SELECT count() != uniqExact(channel_id) FROM channels)
    OR (SELECT count() != uniqExact(campaign_id) FROM campaigns)
    OR (SELECT count() != uniqExact(event_id) FROM raw_ads_events)
    OR (SELECT count() != uniqExact(tuple(campaign_id, event_date, channel_id))
        FROM campaign_kpi),
    'Validation failed: duplicate source identifier or KPI key'
) AS uniqueness_check;

SELECT throwIf(
    countIf(channel_id NOT IN (SELECT channel_id FROM channels)) > 0
    OR countIf(start_date > end_date) > 0,
    'Validation failed: campaign channel or campaign dates'
) AS campaign_reference_check
FROM campaigns;

SELECT throwIf(count() > 0,
    'Validation failed: event campaign, channel or date') AS event_reference_check
FROM raw_ads_events AS r
LEFT JOIN
(
    SELECT campaign_id, channel_id, start_date, end_date, 1 AS present
    FROM campaigns
) AS c ON r.campaign_id = c.campaign_id
WHERE ifNull(c.present, 0) = 0
   OR r.channel_id != c.channel_id
   OR r.event_date < c.start_date OR r.event_date > c.end_date;

SELECT throwIf(
    (SELECT countIf(daily_budget < 0) FROM campaigns) > 0
    OR (SELECT countIf(cost < 0 OR revenue < 0) FROM raw_ads_events) > 0
    OR (SELECT countIf(spend < 0 OR revenue < 0
                      OR impressions < 0 OR clicks < 0 OR conversions < 0)
        FROM campaign_kpi) > 0,
    'Validation failed: negative money or event count'
) AS nonnegative_values_check;

-- Сверяем каждую группу, включая пропущенные и лишние строки витрины.
-- Маркеры работают как с обычными значениями JOIN, так и с join_use_nulls=1.
SELECT throwIf(count() > 0,
    'Validation failed: raw aggregates differ from KPI groups') AS grain_check
FROM
(
    SELECT
        campaign_id, event_date, channel_id,
        countIf(event_type = 'impression') AS raw_impressions,
        countIf(event_type = 'click') AS raw_clicks,
        countIf(event_type = 'conversion') AS raw_conversions,
        sum(cost) AS raw_spend,
        sum(revenue) AS raw_revenue,
        1 AS present
    FROM raw_ads_events
    GROUP BY campaign_id, event_date, channel_id
) AS r
FULL OUTER JOIN
(
    SELECT campaign_id, event_date, channel_id,
           impressions, clicks, conversions, spend, revenue, 1 AS present
    FROM campaign_kpi
) AS k ON r.campaign_id = k.campaign_id
      AND r.event_date = k.event_date
      AND r.channel_id = k.channel_id
WHERE ifNull(r.present, 0) = 0 OR ifNull(k.present, 0) = 0
   OR r.raw_impressions != k.impressions
   OR r.raw_clicks != k.clicks
   OR r.raw_conversions != k.conversions
   OR r.raw_spend != k.spend OR r.raw_revenue != k.revenue;

-- Формулы проверяются после сверки базовых агрегатов.
-- Нулевой знаменатель должен давать 0; NaN и Infinity недопустимы.
SELECT throwIf(countIf(
    NOT isFinite(ctr) OR NOT isFinite(cvr)
    OR NOT isFinite(cpa) OR NOT isFinite(roi)
    OR abs(ctr - if(impressions = 0, 0,
        round(clicks * 100.0 / greatest(impressions, 1), 2))) > 0.000000001
    OR abs(cvr - if(clicks = 0, 0,
        round(conversions * 100.0 / greatest(clicks, 1), 2))) > 0.000000001
    OR abs(cpa - if(conversions = 0, 0,
        round(toFloat64(spend) / greatest(conversions, 1), 2))) > 0.000000001
    OR abs(roi - ifNull(round(
        (toFloat64(revenue) - toFloat64(spend)) * 100.0
        / nullIf(toFloat64(spend), 0.0), 2), 0.0)) > 0.000000001
) > 0, 'Validation failed: non-finite or incorrect KPI formula') AS kpi_formula_check
FROM campaign_kpi;
