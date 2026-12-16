-- =====================================================================
-- RetailIQ 04: product and category analysis (Q11 to Q15)
-- Business question 2: which products and categories generate the most sales?
-- =====================================================================
-- Run all with timings:  python src/run_queries.py sql/04_product_analysis.sql
-- All queries use counted orders only (vw_order_item.is_counted_order = 1).
-- Categories are the English names, 'unknown' for the 610 uncategorised
-- products (cleaning rule 15). Money is BRL.
-- =====================================================================

USE retailiq;


-- ---------------------------------------------------------------------
-- Q11  Top categories by sales, with share and cumulative share (Pareto)
-- Business question: how few categories make up most of the sales?
-- Grain: one row per category (74 rows).
-- Assumptions: orders = orders containing the category, so they overlap
--   across categories and must not be summed. Sales do add up to the total.
--   Ties in sales are broken by category name for the running total.
-- ---------------------------------------------------------------------
WITH by_category AS (
    SELECT
        product_category,
        SUM(price)               AS product_sales,
        COUNT(*)                 AS items_sold,
        COUNT(DISTINCT order_id) AS orders
    FROM vw_order_item
    WHERE is_counted_order = 1
    GROUP BY product_category
)
SELECT
    RANK() OVER (ORDER BY product_sales DESC)                          AS sales_rank,
    product_category,
    product_sales,
    items_sold,
    orders,
    ROUND(100 * product_sales / SUM(product_sales) OVER (), 2)         AS sales_share_pct,
    ROUND(100 * SUM(product_sales) OVER (ORDER BY product_sales DESC, product_category
                                         ROWS UNBOUNDED PRECEDING)
              / SUM(product_sales) OVER (), 2)                         AS cumulative_share_pct
FROM by_category
ORDER BY sales_rank;


-- ---------------------------------------------------------------------
-- Q12  Top 20 products by sales, with their rank by units
-- Business question: which individual products sell the most?
-- Grain: one row per product (20 rows).
-- Assumptions: product IDs are anonymised in Olist, so products are shown by
--   ID and category. units = item lines sold (each line is one unit).
-- ---------------------------------------------------------------------
WITH ranked AS (
    SELECT
        product_id,
        product_category,
        sales_rank,
        RANK() OVER (ORDER BY items_sold DESC) AS units_rank,
        product_sales,
        items_sold,
        orders,
        avg_price
    FROM vw_product_summary
)
SELECT
    sales_rank,
    units_rank,
    product_id,
    product_category,
    product_sales,
    items_sold,
    orders,
    avg_price
FROM ranked
WHERE sales_rank <= 20
ORDER BY sales_rank;


-- ---------------------------------------------------------------------
-- Q13  Monthly sales of the top 5 categories with a 3-month moving average
-- Business question: are the biggest categories growing, flat or seasonal?
-- Grain: one row per category and complete month (5 x 20 = 100 rows).
-- Assumptions: complete months only (2017-01 to 2018-08). The top 5 are
--   chosen by sales in those months. The moving average uses the current
--   and 2 previous rows, so it is left empty for the first 2 months, and the
--   query relies on each top category having all 20 months (checked: rows = 100).
-- ---------------------------------------------------------------------
WITH top_categories AS (
    SELECT product_category
    FROM vw_category_monthly
    WHERE is_partial_month = 0
    GROUP BY product_category
    ORDER BY SUM(product_sales) DESC
    LIMIT 5
),
category_months AS (
    SELECT
        c.product_category,
        c.month,
        c.product_sales,
        ROW_NUMBER() OVER (PARTITION BY c.product_category ORDER BY c.month) AS month_seq
    FROM vw_category_monthly AS c
    JOIN top_categories AS t ON t.product_category = c.product_category
    WHERE c.is_partial_month = 0
)
SELECT
    product_category,
    month,
    product_sales,
    CASE WHEN month_seq >= 3 THEN
        ROUND(AVG(product_sales) OVER (PARTITION BY product_category ORDER BY month
                                       ROWS BETWEEN 2 PRECEDING AND CURRENT ROW), 2)
    END AS moving_avg_3m
FROM category_months
ORDER BY product_category, month;


-- ---------------------------------------------------------------------
-- Q14  Freight-to-price ratio by category
-- Business question: in which categories does shipping cost the most
--   relative to the product, which can put buyers off?
-- Grain: one row per category with at least 100 items sold.
-- Assumptions: ratio = SUM(freight) / SUM(price), a ratio of totals, so big
--   orders are weighted by their value (an average of per-item ratios would
--   let cheap items dominate). Categories under 100 items are left out as noise.
-- ---------------------------------------------------------------------
SELECT
    product_category,
    COUNT(*)                                       AS items_sold,
    SUM(price)                                     AS product_sales,
    SUM(freight_value)                             AS freight_value,
    ROUND(100 * SUM(freight_value) / SUM(price), 2) AS freight_to_price_pct,
    ROUND(AVG(price), 2)                           AS avg_item_price,
    ROUND(AVG(freight_value), 2)                   AS avg_item_freight
FROM vw_order_item
WHERE is_counted_order = 1
GROUP BY product_category
HAVING COUNT(*) >= 100
ORDER BY freight_to_price_pct DESC;


-- ---------------------------------------------------------------------
-- Q15  Category average price versus units sold (price positioning)
-- Business question: are the best-selling categories cheap volume items or
--   expensive items sold in smaller numbers?
-- Grain: one row per category with at least 100 items sold.
-- Assumptions: price band by average item price, in BRL:
--   under 50 = Budget, 50 to under 100 = Mid, 100 to under 200 = Upper,
--   200 and above = Premium. Bands are for reading the chart only.
-- ---------------------------------------------------------------------
WITH by_category AS (
    SELECT
        product_category,
        COUNT(*)             AS items_sold,
        SUM(price)           AS product_sales,
        ROUND(AVG(price), 2) AS avg_item_price
    FROM vw_order_item
    WHERE is_counted_order = 1
    GROUP BY product_category
    HAVING COUNT(*) >= 100
)
SELECT
    product_category,
    avg_item_price,
    CASE
        WHEN avg_item_price < 50  THEN '1 Budget (under 50)'
        WHEN avg_item_price < 100 THEN '2 Mid (50 to 100)'
        WHEN avg_item_price < 200 THEN '3 Upper (100 to 200)'
        ELSE '4 Premium (200+)'
    END AS price_band,
    items_sold,
    RANK() OVER (ORDER BY items_sold DESC)   AS units_rank,
    product_sales,
    RANK() OVER (ORDER BY product_sales DESC) AS sales_rank
FROM by_category
ORDER BY units_rank;
