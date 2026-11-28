USE ad_analytics;

-- Описание таблиц: ключ сортировки, партиции, TTL.
SHOW CREATE TABLE raw_ads_events;
SHOW CREATE TABLE campaign_kpi;

-- Проверка отсечения партиций и гранул при фильтре по датам и кампании.
-- На учебной витрине из 120 строк выигрыш по времени не гарантируется.
EXPLAIN indexes = 1
SELECT event_date, spend, revenue
FROM campaign_kpi
WHERE event_date BETWEEN toDate('2026-11-14') AND toDate('2026-11-20')
  AND campaign_id = 101
ORDER BY event_date;

-- Активные части и объем данных.
SELECT
    table, partition,
    count() AS parts_count,
    sum(rows) AS rows_count,
    formatReadableSize(sum(bytes_on_disk)) AS size
FROM system.parts
WHERE database = 'ad_analytics' AND active
GROUP BY table, partition
ORDER BY table, partition;

-- Идущие в данный момент фоновые слияния.
SELECT database, table, elapsed, progress, num_parts
FROM system.merges
WHERE database = 'ad_analytics';

SYSTEM FLUSH LOGS;

-- Время выполнения запросов к витрине.
SELECT
    event_time, query_duration_ms, read_rows, result_rows,
    formatReadableSize(memory_usage) AS memory
FROM system.query_log
WHERE type = 'QueryFinish'
  AND current_database = 'ad_analytics'
  AND query_kind = 'Select'
  AND is_initial_query = 1
  AND has(tables, 'ad_analytics.campaign_kpi')
ORDER BY event_time DESC
LIMIT 10;
