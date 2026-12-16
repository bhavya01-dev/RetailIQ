-- =====================================================================
-- RetailIQ 06: seller, delivery and satisfaction analysis (Q22 to Q28)
-- Business questions 4, 5 and 6: which sellers perform well or poorly,
-- where do deliveries run late, and do late deliveries hurt reviews?
-- =====================================================================
-- Run all with timings:  python src/run_queries.py sql/06_seller_delivery_analysis.sql
-- Delivery and review metrics use ONLY delivered orders with a delivery
-- date. vw_order leaves delay, lateness and review score empty for every
-- other order, so averages here cannot include them by accident.
-- Days are calendar days. delay_days > 0 means late.
-- =====================================================================

USE retailiq;


-- ---------------------------------------------------------------------
-- Q22  Seller ranking: sales, orders, average review, late-delivery rate
-- Business question: who are the strongest sellers, and are the biggest
--   sellers also reliable?
-- Grain: one row per seller with at least 30 delivered orders (decision b).
-- Assumptions: sales from the seller's own items in counted orders. An order
--   with two sellers counts for both (decision 3). Review = average of
--   per-order review scores on the seller's delivered orders.
-- ---------------------------------------------------------------------
SELECT
    RANK() OVER (ORDER BY product_sales DESC) AS rank_among_qualified,
    sales_rank                                AS rank_among_all_sellers,
    seller_id,
    seller_state,
    product_sales,
    orders,
    delivered_orders,
    avg_review_score,
    ROUND(100 * late_rate, 2)                 AS late_rate_pct,
    avg_delay_days
FROM vw_seller_summary
WHERE meets_min_orders = 1
ORDER BY rank_among_qualified;


-- ---------------------------------------------------------------------
-- Q23  Seller concentration: share of sales from the top 10% of sellers
-- Business question: does the marketplace depend on a few big sellers?
-- Grain: one row per seller decile (10 rows), decile 1 = top sellers.
-- Assumptions: all 3,053 sellers with counted sales. NTILE(10) splits them
--   into 10 equal groups by sales, ties broken by seller_id.
-- ---------------------------------------------------------------------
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


-- ---------------------------------------------------------------------
-- Q24  Delivery delay distribution and on-time rate, by month and overall
-- Business question: how often are deliveries late, and is it getting
--   better or worse?
-- Grain: one row per purchase month with delivered orders, plus an 'ALL' row.
-- Assumptions: purchase month (decision 4). On time = delay of 0 days or
--   less. Bucket shares add up to 100% per row. Late-2018 months only
--   include orders already delivered when the data ends.
-- ---------------------------------------------------------------------
SELECT
    CASE WHEN GROUPING(month) = 1 THEN 'ALL' ELSE CAST(month AS CHAR) END AS purchase_month,
    CASE WHEN GROUPING(month) = 0 THEN MAX(is_partial_month) END           AS is_partial_month,
    COUNT(*)                                                               AS delivered_orders,
    ROUND(100 * AVG(is_on_time), 2)                                        AS on_time_pct,
    ROUND(100 * AVG(delay_bucket = '1-3 days late'), 2)                    AS late_1_3_days_pct,
    ROUND(100 * AVG(delay_bucket = '4+ days late'), 2)                     AS late_4_plus_days_pct,
    ROUND(AVG(delay_days), 2)                                              AS avg_delay_days,
    ROUND(AVG(delivery_days), 2)                                           AS avg_delivery_days
FROM vw_delivered_orders
GROUP BY month WITH ROLLUP
ORDER BY GROUPING(month), month;


-- ---------------------------------------------------------------------
-- Q25  On-time rate and average delay by customer state
-- Business question: which regions get the worst delivery service?
-- Grain: one row per customer state (27 rows).
-- Assumptions: customer (destination) state. Rank 1 = lowest on-time rate.
--   Small states have few orders, so check delivered_orders before
--   drawing conclusions.
-- ---------------------------------------------------------------------
SELECT
    RANK() OVER (ORDER BY AVG(is_on_time))           AS worst_on_time_rank,
    customer_state,
    state_name,
    region,
    COUNT(*)                                         AS delivered_orders,
    ROUND(100 * AVG(is_on_time), 2)                  AS on_time_pct,
    ROUND(100 * AVG(delay_bucket = '4+ days late'), 2) AS late_4_plus_days_pct,
    ROUND(AVG(delay_days), 2)                        AS avg_delay_days,
    ROUND(AVG(delivery_days), 2)                     AS avg_delivery_days
FROM vw_delivered_orders
GROUP BY customer_state, state_name, region
ORDER BY worst_on_time_rank;


-- ---------------------------------------------------------------------
-- Q26  Average review score by delay bucket
-- Business question: do late deliveries lead to lower review scores?
-- Grain: one row per delay bucket (3 rows).
-- Assumptions: review score is first averaged per order (vw_order), so an
--   order with 2 reviews counts once. Orders without a review are counted in
--   delivered_orders but not in the score. Low score = per-order average of
--   2 or less, top score = exactly 5.
-- ---------------------------------------------------------------------
SELECT
    delay_bucket,
    COUNT(*)                                          AS delivered_orders,
    COUNT(avg_review_score)                           AS reviewed_orders,
    ROUND(AVG(avg_review_score), 3)                   AS avg_review_score,
    ROUND(100 * AVG(CASE WHEN avg_review_score IS NULL THEN NULL
                         WHEN avg_review_score <= 2 THEN 1 ELSE 0 END), 2) AS low_score_pct,
    ROUND(100 * AVG(CASE WHEN avg_review_score IS NULL THEN NULL
                         WHEN avg_review_score = 5 THEN 1 ELSE 0 END), 2)  AS top_score_pct
FROM vw_delivered_orders
GROUP BY delay_bucket
ORDER BY FIELD(delay_bucket, 'On time or early', '1-3 days late', '4+ days late');


-- ---------------------------------------------------------------------
-- Q27  Sellers with the worst late-delivery rates
-- Business question: which sellers should be reviewed or coached first?
-- Grain: one row per seller, the 15 worst among sellers with at least 30
--   delivered orders.
-- Assumptions: late rate = late delivered orders / delivered orders, counted
--   once per seller and order. A late order is not always the seller's
--   fault (carrier, distance), so this is a list to investigate, not a verdict.
-- ---------------------------------------------------------------------
SELECT
    RANK() OVER (ORDER BY late_rate DESC) AS worst_late_rank,
    seller_id,
    seller_state,
    delivered_orders,
    late_orders,
    ROUND(100 * late_rate, 2)             AS late_rate_pct,
    avg_delay_days,
    avg_review_score,
    product_sales
FROM vw_seller_summary
WHERE meets_min_orders = 1
ORDER BY worst_late_rank, delivered_orders DESC
LIMIT 15;


-- ---------------------------------------------------------------------
-- Q28  Categories with the highest late-delivery rate
-- Business question: are some kinds of products harder to deliver on time?
-- Grain: one row per category with at least 100 delivered orders (decision c).
-- Assumptions: vw_order_item has one row per item, so it is first reduced to
--   one row per category and order (an order with 3 items of one category
--   must count once). An order with two categories counts in both.
-- ---------------------------------------------------------------------
WITH category_orders AS (
    SELECT DISTINCT
        product_category,
        order_id,
        is_late,
        delay_days,
        avg_review_score
    FROM vw_order_item
    WHERE is_delivery_eligible = 1
)
SELECT
    RANK() OVER (ORDER BY AVG(is_late) DESC) AS worst_late_rank,
    product_category,
    COUNT(*)                                 AS delivered_orders,
    SUM(is_late)                             AS late_orders,
    ROUND(100 * AVG(is_late), 2)             AS late_rate_pct,
    ROUND(AVG(delay_days), 2)                AS avg_delay_days,
    ROUND(AVG(avg_review_score), 2)          AS avg_review_score
FROM category_orders
GROUP BY product_category
HAVING COUNT(*) >= 100
ORDER BY worst_late_rank;
