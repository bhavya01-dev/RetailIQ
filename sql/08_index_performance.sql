-- =====================================================================
-- RetailIQ 08: index demonstration (EXPLAIN ANALYZE with and without indexes)
-- =====================================================================
-- Results and plain-language explanation: docs/index_performance.md
--
-- What this script does, in order:
--   PART 1  EXPLAIN ANALYZE four queries WITH the analysis indexes
--   PART 2  drop the 6 analysis indexes from sql/01_schema.sql section 5
--   PART 3  the same four EXPLAIN ANALYZE statements WITHOUT them
--   PART 4  re-create the 6 indexes exactly as sql/01_schema.sql defines them
--   PART 5  list every index, to prove the schema is back to its defined state
--
-- Never dropped: primary keys, unique keys and the indexes that back
-- foreign keys (idx_order_customer, idx_order_purchase_date,
-- idx_item_product, idx_item_seller, idx_review_order). Foreign keys need them.
--
-- I01 and I02 are the two heaviest analysis queries (Q13 and Q23), copied
-- unchanged from sql/04 and sql/06. I03 and I04 are extra, selective
-- queries that show the kind of work an index is built for.
--
-- Run:  mysql -u retailiq_app -p --table < sql/08_index_performance.sql
-- If the script stops after PART 2, run the PART 4 statements on their own
-- to restore the indexes.
-- =====================================================================

USE retailiq;


-- ---------------------------------------------------------------------
-- PART 1: WITH the analysis indexes
-- ---------------------------------------------------------------------
-- I01  Q13 (heaviest query, 7.4 s): top 5 categories, 3-month moving average
EXPLAIN ANALYZE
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

-- I02  Q23 (second heaviest, 4.6 s): seller concentration by decile
EXPLAIN ANALYZE
WITH deciles AS (
    SELECT
        seller_id,
        product_sales,
        NTILE(10) OVER (ORDER BY product_sales DESC, seller_id) AS sales_decile
    FROM vw_seller_summary
)
SELECT
    sales_decile,
    COUNT(*)                                                         AS sellers,
    SUM(product_sales)                                               AS product_sales,
    MIN(product_sales)                                               AS min_seller_sales,
    ROUND(100 * SUM(product_sales) / SUM(SUM(product_sales)) OVER (), 2) AS sales_share_pct,
    ROUND(100 * SUM(SUM(product_sales)) OVER (ORDER BY sales_decile)
              / SUM(SUM(product_sales)) OVER (), 2)                  AS cumulative_share_pct
FROM deciles
GROUP BY sales_decile
ORDER BY sales_decile;

-- I03  Extra, selective: orders by status on Black Friday 2017 (one day, 1,176 of 99,441 orders)
EXPLAIN ANALYZE
SELECT
    order_status,
    COUNT(*) AS orders
FROM fact_order
WHERE order_purchase_timestamp >= '2017-11-24'
  AND order_purchase_timestamp <  '2017-11-25'
GROUP BY order_status;

-- I04  Extra, selective: one person's order history (the customer with 16 counted orders)
EXPLAIN ANALYZE
SELECT
    c.customer_unique_id,
    o.order_id,
    o.order_status,
    o.order_purchase_timestamp
FROM dim_customer AS c
JOIN fact_order   AS o ON o.customer_id = c.customer_id
WHERE c.customer_unique_id = '8d50f5eadf50201ccdcedfb9e2ac8455'
ORDER BY o.order_purchase_timestamp;


-- ---------------------------------------------------------------------
-- PART 2: drop the 6 analysis indexes (no key depends on them)
-- ---------------------------------------------------------------------
DROP INDEX idx_order_purchase_ts ON fact_order;
DROP INDEX idx_order_status_purchase ON fact_order;
DROP INDEX idx_customer_unique ON dim_customer;
DROP INDEX idx_customer_state ON dim_customer;
DROP INDEX idx_seller_state ON dim_seller;
DROP INDEX idx_product_category_en ON dim_product;


-- ---------------------------------------------------------------------
-- PART 3: WITHOUT the analysis indexes (same statements as PART 1)
-- ---------------------------------------------------------------------
-- I01  Q13 (heaviest query, 7.4 s): top 5 categories, 3-month moving average
EXPLAIN ANALYZE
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

-- I02  Q23 (second heaviest, 4.6 s): seller concentration by decile
EXPLAIN ANALYZE
WITH deciles AS (
    SELECT
        seller_id,
        product_sales,
        NTILE(10) OVER (ORDER BY product_sales DESC, seller_id) AS sales_decile
    FROM vw_seller_summary
)
SELECT
    sales_decile,
    COUNT(*)                                                         AS sellers,
    SUM(product_sales)                                               AS product_sales,
    MIN(product_sales)                                               AS min_seller_sales,
    ROUND(100 * SUM(product_sales) / SUM(SUM(product_sales)) OVER (), 2) AS sales_share_pct,
    ROUND(100 * SUM(SUM(product_sales)) OVER (ORDER BY sales_decile)
              / SUM(SUM(product_sales)) OVER (), 2)                  AS cumulative_share_pct
FROM deciles
GROUP BY sales_decile
ORDER BY sales_decile;

-- I03  Extra, selective: orders by status on Black Friday 2017 (one day, 1,176 of 99,441 orders)
EXPLAIN ANALYZE
SELECT
    order_status,
    COUNT(*) AS orders
FROM fact_order
WHERE order_purchase_timestamp >= '2017-11-24'
  AND order_purchase_timestamp <  '2017-11-25'
GROUP BY order_status;

-- I04  Extra, selective: one person's order history (the customer with 16 counted orders)
EXPLAIN ANALYZE
SELECT
    c.customer_unique_id,
    o.order_id,
    o.order_status,
    o.order_purchase_timestamp
FROM dim_customer AS c
JOIN fact_order   AS o ON o.customer_id = c.customer_id
WHERE c.customer_unique_id = '8d50f5eadf50201ccdcedfb9e2ac8455'
ORDER BY o.order_purchase_timestamp;


-- ---------------------------------------------------------------------
-- PART 4: restore, copied from sql/01_schema.sql section 5
-- ---------------------------------------------------------------------
CREATE INDEX idx_order_purchase_ts ON fact_order (order_purchase_timestamp);
CREATE INDEX idx_order_status_purchase ON fact_order (order_status, order_purchase_timestamp);
CREATE INDEX idx_customer_unique ON dim_customer (customer_unique_id);
CREATE INDEX idx_customer_state ON dim_customer (customer_state);
CREATE INDEX idx_seller_state ON dim_seller (seller_state);
CREATE INDEX idx_product_category_en ON dim_product (product_category_name_english);


-- ---------------------------------------------------------------------
-- PART 5: verify. Expected: 22 indexes, the same list as before PART 2.
-- ---------------------------------------------------------------------
SELECT
    table_name,
    index_name,
    GROUP_CONCAT(column_name ORDER BY seq_in_index) AS index_columns,
    MAX(non_unique)                                 AS non_unique
FROM information_schema.statistics
WHERE table_schema = 'retailiq'
GROUP BY table_name, index_name
ORDER BY table_name, index_name;
