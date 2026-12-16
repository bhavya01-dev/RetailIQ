-- =====================================================================
-- RetailIQ 03: sales analysis (Q05 to Q10)
-- Business question 1: how much are we selling, and how is it changing?
-- =====================================================================
-- Run all with timings:  python src/run_queries.py sql/03_sales_analysis.sql
-- Metric rules (counted orders, AOV without freight, partial months) come
-- from the reporting views in sql/07_reporting_views.sql, never re-written here.
-- Money is BRL.
-- =====================================================================

USE retailiq;


-- ---------------------------------------------------------------------
-- Q05  Headline KPIs
-- Business question: what are total product sales, freight, orders, AOV and
--   unique customers over the whole dataset?
-- Grain: one row.
-- Assumptions: counted orders only (vw_order.is_counted_order = 1).
--   AOV = product sales / counted orders, freight excluded.
--   Unique customers = distinct customer_unique_id (real people).
-- ---------------------------------------------------------------------
SELECT
    SUM(product_sales)                          AS product_sales,
    SUM(freight_value)                          AS freight_value,
    COUNT(*)                                    AS orders,
    ROUND(SUM(product_sales) / COUNT(*), 2)     AS aov,
    COUNT(DISTINCT customer_unique_id)          AS unique_customers,
    SUM(item_count)                             AS items_sold,
    ROUND(SUM(item_count) / COUNT(*), 3)        AS items_per_order
FROM vw_order
WHERE is_counted_order = 1;


-- ---------------------------------------------------------------------
-- Q06  Monthly sales, orders and AOV, with the partial-month flag
-- Business question: how do sales move month by month?
-- Grain: one row per month, 2016-09 to 2018-10 (26 rows).
-- Assumptions: month = purchase month. Months outside 2017-01 to 2018-08
--   are flagged partial and must not be read as trend points. 2016-11 has
--   no orders and 2018-10 has only canceled orders, so both show 0.
-- ---------------------------------------------------------------------
SELECT
    month,
    is_partial_month,
    orders,
    product_sales,
    freight_value,
    aov,
    unique_customers
FROM vw_monthly_sales
ORDER BY month;


-- ---------------------------------------------------------------------
-- Q07  Month-over-month growth
-- Business question: is the business growing, and in which months did it
--   speed up or slow down?
-- Grain: one row per complete month (20 rows).
-- Assumptions: growth is computed only when BOTH months are complete, so
--   2017-01 (previous month partial) has no growth value.
-- ---------------------------------------------------------------------
WITH monthly AS (
    SELECT
        month,
        is_partial_month,
        product_sales,
        orders,
        LAG(product_sales)    OVER (ORDER BY month) AS prev_sales,
        LAG(orders)           OVER (ORDER BY month) AS prev_orders,
        LAG(is_partial_month) OVER (ORDER BY month) AS prev_is_partial
    FROM vw_monthly_sales
)
SELECT
    month,
    product_sales,
    prev_sales,
    CASE WHEN prev_is_partial = 0
         THEN ROUND(100 * (product_sales - prev_sales) / NULLIF(prev_sales, 0), 2) END AS sales_growth_pct,
    orders,
    CASE WHEN prev_is_partial = 0
         THEN ROUND(100 * (orders - prev_orders) / NULLIF(prev_orders, 0), 2) END   AS orders_growth_pct
FROM monthly
WHERE is_partial_month = 0
ORDER BY month;


-- ---------------------------------------------------------------------
-- Q08  Cumulative sales by month
-- Business question: how quickly did the business build up its total sales?
-- Grain: one row per month (26 rows).
-- Assumptions: running total over all months in order, partial months
--   included (they are part of the total). Share is of the final total.
-- ---------------------------------------------------------------------
SELECT
    month,
    is_partial_month,
    product_sales,
    SUM(product_sales) OVER (ORDER BY month ROWS UNBOUNDED PRECEDING) AS cumulative_sales,
    ROUND(100 * SUM(product_sales) OVER (ORDER BY month ROWS UNBOUNDED PRECEDING)
              / SUM(product_sales) OVER (), 2)                         AS cumulative_share_pct
FROM vw_monthly_sales
ORDER BY month;


-- ---------------------------------------------------------------------
-- Q09  Order status distribution by month
-- Business question: how many orders fail (canceled or unavailable) or are
--   still open, and does that change over time?
-- Grain: one row per month and status that exists (136 rows).
-- Assumptions: ALL orders, every status (architecture 8.1: the status
--   chart shows all statuses). Share is within the month.
-- ---------------------------------------------------------------------
SELECT
    month,
    is_partial_month,
    order_status,
    orders,
    ROUND(100 * orders / SUM(orders) OVER (PARTITION BY month), 2) AS share_of_month_pct,
    counted_orders
FROM vw_monthly_order_status
ORDER BY month, orders DESC;


-- ---------------------------------------------------------------------
-- Q10  Sales by customer state, share of total and rank
-- Business question: where do sales come from geographically?
-- Grain: one row per customer state (27 rows).
-- Assumptions: counted orders, state of the delivery address on the order
--   (dim_customer is one row per order, so this is exact per order).
-- ---------------------------------------------------------------------
WITH by_state AS (
    SELECT
        customer_state,
        COUNT(*)                           AS orders,
        SUM(product_sales)                 AS product_sales,
        COUNT(DISTINCT customer_unique_id) AS unique_customers
    FROM vw_order
    WHERE is_counted_order = 1
    GROUP BY customer_state
)
SELECT
    RANK() OVER (ORDER BY s.product_sales DESC)                    AS sales_rank,
    s.customer_state,
    st.state_name,
    st.region,
    s.orders,
    s.product_sales,
    ROUND(100 * s.product_sales / SUM(s.product_sales) OVER (), 2) AS sales_share_pct,
    ROUND(s.product_sales / s.orders, 2)                           AS aov,
    s.unique_customers
FROM by_state AS s
LEFT JOIN vw_brazil_state AS st ON st.state_code = s.customer_state
ORDER BY sales_rank;
