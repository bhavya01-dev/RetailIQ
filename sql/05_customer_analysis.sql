-- =====================================================================
-- RetailIQ 05: customer analysis (Q16 to Q21)
-- Business question 3: which customers come back, and how valuable are they?
-- =====================================================================
-- Run all with timings:  python src/run_queries.py sql/05_customer_analysis.sql
-- A customer is a real person (customer_unique_id), never customer_id,
-- which Olist creates fresh for every order. Counted orders only.
-- RFM snapshot, segments and the high-value flag are defined ONCE in
-- vw_customer_summary (sql/07_reporting_views.sql).
-- =====================================================================

USE retailiq;


-- ---------------------------------------------------------------------
-- Q16  Repeat customer rate, overall and by state
-- Business question: what share of customers buy more than once, and does
--   it differ by state?
-- Grain: one row per customer state, plus an 'ALL' total row (28 rows).
-- Assumptions: repeat customer = 2 or more counted orders. State = state of
--   the person's first counted order (decision a), so each person is in
--   exactly one state and the states add up to the total.
-- ---------------------------------------------------------------------
SELECT
    CASE WHEN GROUPING(customer_state) = 1 THEN 'ALL' ELSE customer_state END AS state,
    COUNT(*)                                AS customers,
    SUM(is_repeat_customer)                 AS repeat_customers,
    ROUND(100 * AVG(is_repeat_customer), 2) AS repeat_rate_pct
FROM vw_customer_summary
GROUP BY customer_state WITH ROLLUP
ORDER BY GROUPING(customer_state) DESC, customers DESC;


-- ---------------------------------------------------------------------
-- Q17  Distribution of orders per customer
-- Business question: how many customers buy once, twice, three times ...?
-- Grain: one row per number of orders.
-- Assumptions: counted orders per person over the whole dataset.
-- ---------------------------------------------------------------------
SELECT
    orders                                                        AS orders_per_customer,
    COUNT(*)                                                      AS customers,
    ROUND(100 * COUNT(*) / SUM(COUNT(*)) OVER (), 2)              AS customer_share_pct,
    SUM(product_sales)                                            AS product_sales,
    ROUND(100 * SUM(product_sales) / SUM(SUM(product_sales)) OVER (), 2) AS sales_share_pct
FROM vw_customer_summary
GROUP BY orders
ORDER BY orders;


-- ---------------------------------------------------------------------
-- Q18  RFM base table
-- Business question: for every customer, how recently, how often and how
--   much did they buy?
-- Grain: one row per customer_unique_id (94,983 rows).
-- Assumptions: snapshot = last counted order date + 1 day = 2018-09-04
--   (the snapshot_date column proves it is the same for everyone).
--   R = days from last order to the snapshot, F = counted orders,
--   M = product sales in BRL (freight excluded).
-- ---------------------------------------------------------------------
SELECT
    customer_unique_id,
    last_order_date,
    DATE_ADD(last_order_date, INTERVAL recency_days DAY) AS snapshot_date,
    recency_days,
    orders        AS frequency,
    product_sales AS monetary
FROM vw_customer_summary
ORDER BY monetary DESC, customer_unique_id;


-- ---------------------------------------------------------------------
-- Q19  Segment and high-value flag per customer
-- Business question: which group does each customer belong to?
-- Grain: one row per customer_unique_id (94,983 rows).
-- Assumptions (approved at Checkpoint A, defined in vw_customer_summary):
--   Champions = 2+ orders and last order 180 days or less before snapshot
--   Loyal     = 2+ orders, last order more than 180 days ago
--   New       = 1 order, 90 days or less
--   Cooling   = 1 order, 91 to 365 days
--   Lapsed    = 1 order, more than 365 days
--   High value = spend at or above the NTILE(5) top-quintile cut-off
--   (179.90 BRL), ties included.
-- ---------------------------------------------------------------------
SELECT
    customer_unique_id,
    recency_days,
    orders,
    product_sales,
    segment,
    spend_quintile,
    is_high_value
FROM vw_customer_summary
ORDER BY FIELD(segment, 'Champions', 'Loyal', 'New', 'Cooling', 'Lapsed'),
         product_sales DESC, customer_unique_id;


-- ---------------------------------------------------------------------
-- Q20  Segment summary: customers, share of sales, average spend
-- Business question: how much of the business does each segment represent?
-- Grain: one row per segment (5 rows).
-- Assumptions: segment rules as in Q19. Shares are of all 94,983 customers
--   and of total counted product sales.
-- ---------------------------------------------------------------------
SELECT
    segment,
    COUNT(*)                                                      AS customers,
    ROUND(100 * COUNT(*) / SUM(COUNT(*)) OVER (), 2)              AS customer_share_pct,
    SUM(product_sales)                                            AS product_sales,
    ROUND(100 * SUM(product_sales) / SUM(SUM(product_sales)) OVER (), 2) AS sales_share_pct,
    ROUND(AVG(product_sales), 2)                                  AS avg_spend,
    ROUND(AVG(orders), 2)                                         AS avg_orders,
    ROUND(AVG(recency_days), 0)                                   AS avg_recency_days,
    ROUND(100 * AVG(is_high_value), 1)                            AS high_value_pct
FROM vw_customer_summary
GROUP BY segment
ORDER BY FIELD(segment, 'Champions', 'Loyal', 'New', 'Cooling', 'Lapsed');


-- ---------------------------------------------------------------------
-- Q21  Monthly cohort retention (months 1 to 6 after the first order)
-- Business question: of the people who first bought in a given month, what
--   share bought again 1, 2 ... 6 months later?
-- Grain: one row per complete cohort month (20 rows), months as columns.
-- Assumptions: cohort = month of the first counted order. A month offset
--   that lies after the last complete month (2018-08) has not been observed
--   yet and is left empty, so it is not mistaken for 0% retention.
--   Month 0 is always 100% and is not shown.
-- ---------------------------------------------------------------------
WITH last_complete AS (
    SELECT MAX(month) AS last_month FROM vw_month WHERE is_partial_month = 0
),
pivoted AS (
    SELECT
        cohort_month,
        MAX(cohort_size) AS cohort_size,
        SUM(CASE WHEN months_since_first_order = 1 THEN retention_rate ELSE 0 END) AS m1,
        SUM(CASE WHEN months_since_first_order = 2 THEN retention_rate ELSE 0 END) AS m2,
        SUM(CASE WHEN months_since_first_order = 3 THEN retention_rate ELSE 0 END) AS m3,
        SUM(CASE WHEN months_since_first_order = 4 THEN retention_rate ELSE 0 END) AS m4,
        SUM(CASE WHEN months_since_first_order = 5 THEN retention_rate ELSE 0 END) AS m5,
        SUM(CASE WHEN months_since_first_order = 6 THEN retention_rate ELSE 0 END) AS m6
    FROM vw_customer_cohorts
    WHERE is_partial_cohort = 0
    GROUP BY cohort_month
)
SELECT
    p.cohort_month,
    p.cohort_size,
    CASE WHEN DATE_ADD(p.cohort_month, INTERVAL 1 MONTH) <= l.last_month THEN ROUND(100 * p.m1, 2) END AS m1_pct,
    CASE WHEN DATE_ADD(p.cohort_month, INTERVAL 2 MONTH) <= l.last_month THEN ROUND(100 * p.m2, 2) END AS m2_pct,
    CASE WHEN DATE_ADD(p.cohort_month, INTERVAL 3 MONTH) <= l.last_month THEN ROUND(100 * p.m3, 2) END AS m3_pct,
    CASE WHEN DATE_ADD(p.cohort_month, INTERVAL 4 MONTH) <= l.last_month THEN ROUND(100 * p.m4, 2) END AS m4_pct,
    CASE WHEN DATE_ADD(p.cohort_month, INTERVAL 5 MONTH) <= l.last_month THEN ROUND(100 * p.m5, 2) END AS m5_pct,
    CASE WHEN DATE_ADD(p.cohort_month, INTERVAL 6 MONTH) <= l.last_month THEN ROUND(100 * p.m6, 2) END AS m6_pct
FROM pivoted AS p
CROSS JOIN last_complete AS l
ORDER BY p.cohort_month;
