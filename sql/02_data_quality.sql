-- =====================================================================
-- RetailIQ 02: data quality queries (Q01 to Q04)
-- =====================================================================
-- Run all with timings:  python src/run_queries.py sql/02_data_quality.sql
-- Or paste one query into MySQL Workbench or the mysql client.
-- These checks read the base tables on purpose (they test the load itself),
-- except Q04, which uses vw_order for its per-order totals.
-- =====================================================================

USE retailiq;


-- ---------------------------------------------------------------------
-- Q01  Row counts per table versus the processed CSV expectations
-- Business question: can every later number be trusted, starting with
--   "did every cleaned row arrive in MySQL"?
-- Grain: one row per table (9 rows).
-- Assumptions: the expected count of each loaded file is the rows_after
--   of the LAST cleaning step logged for that file in etl_quality_log.
--   dim_date is built by the loader (whole years 2016 to 2018), and the log
--   itself has 43 steps.
-- ---------------------------------------------------------------------
WITH actual AS (
    SELECT 'dim_customer' AS table_name, 'customers' AS source_file, COUNT(*) AS actual_rows FROM dim_customer
    UNION ALL SELECT 'dim_product',     'products',       COUNT(*) FROM dim_product
    UNION ALL SELECT 'dim_seller',      'sellers',        COUNT(*) FROM dim_seller
    UNION ALL SELECT 'fact_order',      'orders',         COUNT(*) FROM fact_order
    UNION ALL SELECT 'fact_order_item', 'order_items',    COUNT(*) FROM fact_order_item
    UNION ALL SELECT 'fact_payment',    'order_payments', COUNT(*) FROM fact_payment
    UNION ALL SELECT 'fact_review',     'order_reviews',  COUNT(*) FROM fact_review
    UNION ALL SELECT 'dim_date',        'built by loader',     COUNT(*) FROM dim_date
    UNION ALL SELECT 'etl_quality_log', 'etl_quality_log.csv', COUNT(*) FROM etl_quality_log
),
last_step AS (                               -- the final logged step of each source file
    SELECT
        file_name,
        rows_after,
        ROW_NUMBER() OVER (PARTITION BY file_name ORDER BY log_id DESC) AS step_rank
    FROM etl_quality_log
),
expected AS (
    SELECT
        a.table_name,
        a.source_file,
        CASE a.table_name
            WHEN 'dim_date'        THEN DATEDIFF('2018-12-31', '2016-01-01') + 1
            WHEN 'etl_quality_log' THEN 43
            ELSE l.rows_after
        END AS expected_rows,
        a.actual_rows
    FROM actual AS a
    LEFT JOIN last_step AS l
           ON l.file_name = a.source_file
          AND l.step_rank = 1
)
SELECT
    table_name,
    source_file AS expected_from,
    expected_rows,
    actual_rows,
    CASE WHEN expected_rows = actual_rows THEN 'PASS' ELSE 'FAIL' END AS status
FROM expected
ORDER BY table_name;


-- ---------------------------------------------------------------------
-- Q02  Orphan-key checks across every foreign-key relationship
-- Business question: does every item, payment and review belong to a real
--   order, and every order to a real customer and date?
-- Grain: one row per relationship (7 rows).
-- Assumptions: an orphan is a child row whose parent key finds no match in a
--   LEFT JOIN. MySQL foreign keys already prevent orphans, so 0 is expected.
-- ---------------------------------------------------------------------
SELECT 'fact_order.customer_id -> dim_customer' AS relationship, COUNT(*) AS child_rows,
       SUM(p.customer_id IS NULL) AS orphan_rows
FROM fact_order AS c LEFT JOIN dim_customer AS p ON p.customer_id = c.customer_id
UNION ALL
SELECT 'fact_order.order_purchase_date -> dim_date', COUNT(*), SUM(p.date_key IS NULL)
FROM fact_order AS c LEFT JOIN dim_date AS p ON p.date_key = c.order_purchase_date
UNION ALL
SELECT 'fact_order_item.order_id -> fact_order', COUNT(*), SUM(p.order_id IS NULL)
FROM fact_order_item AS c LEFT JOIN fact_order AS p ON p.order_id = c.order_id
UNION ALL
SELECT 'fact_order_item.product_id -> dim_product', COUNT(*), SUM(p.product_id IS NULL)
FROM fact_order_item AS c LEFT JOIN dim_product AS p ON p.product_id = c.product_id
UNION ALL
SELECT 'fact_order_item.seller_id -> dim_seller', COUNT(*), SUM(p.seller_id IS NULL)
FROM fact_order_item AS c LEFT JOIN dim_seller AS p ON p.seller_id = c.seller_id
UNION ALL
SELECT 'fact_payment.order_id -> fact_order', COUNT(*), SUM(p.order_id IS NULL)
FROM fact_payment AS c LEFT JOIN fact_order AS p ON p.order_id = c.order_id
UNION ALL
SELECT 'fact_review.order_id -> fact_order', COUNT(*), SUM(p.order_id IS NULL)
FROM fact_review AS c LEFT JOIN fact_order AS p ON p.order_id = c.order_id;


-- ---------------------------------------------------------------------
-- Q03  Missing delivery dates and date-inconsistency flags by order status
-- Business question: which orders are unusable for delivery metrics, and are
--   the timestamp problems concentrated in one status?
-- Grain: one row per order status (8 rows).
-- Assumptions: flags come from the cleaning step (docs/dataset.md rules 5 to 7).
--   Only delivered orders WITH a delivery date enter delivery metrics.
-- ---------------------------------------------------------------------
SELECT
    order_status,
    COUNT(*)                                        AS orders,
    SUM(order_delivered_customer_date IS NULL)      AS missing_delivery_date,
    SUM(is_delivered_without_date)                  AS flag_delivered_without_date,
    SUM(is_canceled_with_delivery_date)             AS flag_canceled_with_delivery_date,
    SUM(is_date_inconsistent)                       AS flag_date_inconsistent,
    ROUND(100 * AVG(is_date_inconsistent), 2)       AS date_inconsistent_pct,
    SUM(order_status = 'delivered' AND order_delivered_customer_date IS NOT NULL)
                                                    AS usable_for_delivery_metrics
FROM fact_order
GROUP BY order_status
ORDER BY orders DESC;


-- ---------------------------------------------------------------------
-- Q04  Item sales versus payment totals per order: size and cause of the gap
-- Business question: why do payments (16.0M BRL) exceed price plus freight
--   (15.8M BRL), and is the difference explainable?
-- Grain: one row per gap bucket, plus a grand-total row (WITH ROLLUP).
-- Assumptions: gap = payment_total minus (product_sales + freight_value),
--   per order, all statuses. Within 1 cent counts as a match (rounding).
--   The dataset cannot prove why 303 orders differ (vouchers and installment
--   interest are plausible), so they are measured, not explained away.
-- ---------------------------------------------------------------------
WITH order_gap AS (
    SELECT
        order_id,
        payment_total - (product_sales + freight_value) AS gap,
        CASE
            WHEN has_no_items = 1                                         THEN '1 No items, payment only'
            WHEN has_no_payment = 1                                       THEN '2 Items, no payment record'
            WHEN ABS(payment_total - (product_sales + freight_value)) <= 0.01 THEN '3 Match within 1 cent'
            WHEN payment_total > product_sales + freight_value            THEN '4 Payment higher than items'
            ELSE '5 Payment lower than items'
        END AS gap_bucket
    FROM vw_order
)
SELECT
    CASE WHEN GROUPING(gap_bucket) = 1 THEN 'Total' ELSE gap_bucket END AS bucket,
    COUNT(*)                                           AS orders,
    SUM(gap)                                           AS total_gap_brl,
    ROUND(AVG(gap), 2)                                 AS avg_gap_brl,
    ROUND(100 * COUNT(*) / (SELECT COUNT(*) FROM fact_order), 2) AS share_of_orders_pct
FROM order_gap
GROUP BY gap_bucket WITH ROLLUP
ORDER BY GROUPING(gap_bucket), gap_bucket;
