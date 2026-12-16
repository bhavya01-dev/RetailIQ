-- =====================================================================
-- RetailIQ reporting layer: views that hold every metric rule ONCE
-- =====================================================================
-- Run with:  python src/db.py sql/07_reporting_views.sql
-- Re-runnable: every view uses CREATE OR REPLACE VIEW.
-- Plan and decisions: docs/sql_catalog.md (approved at Phase 3 Checkpoint A).
--
-- Rules (docs/architecture.md section 8 and Checkpoint 1):
--   Counted order (sales)   status not canceled or unavailable, and the order has items
--   Delivery and review     status delivered, and a customer delivery date exists
--   Product sales           SUM(price), freight excluded
--   AOV                     product sales divided by counted orders
--   Days                    calendar days (DATEDIFF on dates), positive delay = late
--   Month of an order       month of the purchase timestamp, as the first day of the month
--
-- Grain warning: items, payments and reviews are each aggregated to one
-- row per order in their own CTE BEFORE they are joined. Joining the raw
-- tables first would multiply rows and inflate totals.
--
-- File convention (src/db.py splits on semicolons): no semicolons and no
-- double dashes inside comments or text values.
-- =====================================================================

USE retailiq;


-- ---------------------------------------------------------------------
-- 1. vw_month: one row per calendar month from the first to the last order month
--    The ONLY place the partial-month rule lives (catalog section 4):
--    complete months are 2017-01 to 2018-08, everything else is partial.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_month AS
SELECT
    d.date_key                                         AS month,
    d.year_month_key,
    d.year,
    d.month                                            AS month_number,
    d.month_name,
    CASE WHEN d.date_key BETWEEN '2017-01-01' AND '2018-08-01'
         THEN 0 ELSE 1 END                             AS is_partial_month
FROM dim_date AS d
WHERE d.day_of_month = 1
  AND d.date_key >= (SELECT DATE_SUB(MIN(order_purchase_date),
                                     INTERVAL DAYOFMONTH(MIN(order_purchase_date)) - 1 DAY)
                     FROM fact_order)
  AND d.date_key <= (SELECT MAX(order_purchase_date) FROM fact_order);


-- ---------------------------------------------------------------------
-- 2. vw_brazil_state: one row per Brazilian state (27)
--    Readable names and official regions for labels and Tableau maps.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_brazil_state AS
SELECT s.state_code, s.state_name, s.region
FROM (
    VALUES
        ROW('AC', 'Acre',                'Norte'),
        ROW('AL', 'Alagoas',             'Nordeste'),
        ROW('AP', 'Amapá',               'Norte'),
        ROW('AM', 'Amazonas',            'Norte'),
        ROW('BA', 'Bahia',               'Nordeste'),
        ROW('CE', 'Ceará',               'Nordeste'),
        ROW('DF', 'Distrito Federal',    'Centro-Oeste'),
        ROW('ES', 'Espírito Santo',      'Sudeste'),
        ROW('GO', 'Goiás',               'Centro-Oeste'),
        ROW('MA', 'Maranhão',            'Nordeste'),
        ROW('MT', 'Mato Grosso',         'Centro-Oeste'),
        ROW('MS', 'Mato Grosso do Sul',  'Centro-Oeste'),
        ROW('MG', 'Minas Gerais',        'Sudeste'),
        ROW('PA', 'Pará',                'Norte'),
        ROW('PB', 'Paraíba',             'Nordeste'),
        ROW('PR', 'Paraná',              'Sul'),
        ROW('PE', 'Pernambuco',          'Nordeste'),
        ROW('PI', 'Piauí',               'Nordeste'),
        ROW('RJ', 'Rio de Janeiro',      'Sudeste'),
        ROW('RN', 'Rio Grande do Norte', 'Nordeste'),
        ROW('RS', 'Rio Grande do Sul',   'Sul'),
        ROW('RO', 'Rondônia',            'Norte'),
        ROW('RR', 'Roraima',             'Norte'),
        ROW('SC', 'Santa Catarina',      'Sul'),
        ROW('SP', 'São Paulo',           'Sudeste'),
        ROW('SE', 'Sergipe',             'Nordeste'),
        ROW('TO', 'Tocantins',           'Norte')
) AS s (state_code, state_name, region);


-- ---------------------------------------------------------------------
-- 3. vw_order: one row per order (99,441). THE KEY VIEW.
--    is_counted_order      = sales rule
--    is_delivery_eligible  = delivery and review rule
--    Delivery metrics AND avg_review_score are NULL unless the order is
--    delivery-eligible, so AVG() over any view applies the rule by itself.
--    review_count is a plain fact and is filled for every order.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_order AS
WITH
items AS (                                   -- one row per order that has items
    SELECT
        order_id,
        COUNT(*)                  AS item_count,
        COUNT(DISTINCT seller_id) AS seller_count,
        SUM(price)                AS product_sales,
        SUM(freight_value)        AS freight_value
    FROM fact_order_item
    GROUP BY order_id
),
payments AS (                                -- one row per order that has payments
    SELECT
        order_id,
        COUNT(*)           AS payment_count,
        SUM(payment_value) AS payment_total
    FROM fact_payment
    GROUP BY order_id
),
reviews AS (                                 -- one row per order that has reviews
    SELECT
        order_id,
        COUNT(*)          AS review_count,
        AVG(review_score) AS avg_review_score   -- each order counts once
    FROM fact_review
    GROUP BY order_id
),
orders_ruled AS (                            -- the two inclusion rules, written once
    SELECT
        o.*,
        CASE WHEN o.order_status NOT IN ('canceled', 'unavailable') AND o.has_no_items = 0
             THEN 1 ELSE 0 END AS is_counted_order,
        CASE WHEN o.order_status = 'delivered' AND o.order_delivered_customer_date IS NOT NULL
             THEN 1 ELSE 0 END AS is_delivery_eligible,
        DATE_SUB(o.order_purchase_date,
                 INTERVAL DAYOFMONTH(o.order_purchase_date) - 1 DAY) AS order_month
    FROM fact_order AS o
),
orders_measured AS (                         -- delivery metrics, only for eligible orders
    SELECT
        r.*,
        CASE WHEN r.is_delivery_eligible = 1
             THEN DATEDIFF(r.order_delivered_customer_date, r.order_purchase_timestamp) END AS delivery_days,
        CASE WHEN r.is_delivery_eligible = 1
             THEN DATEDIFF(r.order_delivered_customer_date, r.order_estimated_delivery_date) END AS delay_days
    FROM orders_ruled AS r
)
SELECT
    o.order_id,
    o.customer_id,
    c.customer_unique_id,
    c.customer_state,
    o.order_status,
    o.order_purchase_timestamp,
    o.order_purchase_date,
    o.order_month,
    m.is_partial_month,
    o.order_approved_at,
    o.order_delivered_carrier_date,
    o.order_delivered_customer_date,
    o.order_estimated_delivery_date,
    o.is_counted_order,
    o.is_delivery_eligible,
    COALESCE(i.item_count, 0)       AS item_count,
    COALESCE(i.seller_count, 0)     AS seller_count,
    COALESCE(i.product_sales, 0)    AS product_sales,
    COALESCE(i.freight_value, 0)    AS freight_value,
    COALESCE(p.payment_count, 0)    AS payment_count,
    COALESCE(p.payment_total, 0)    AS payment_total,
    COALESCE(rv.review_count, 0)    AS review_count,
    CASE WHEN o.is_delivery_eligible = 1 THEN rv.avg_review_score END AS avg_review_score,
    o.delivery_days,
    o.delay_days,
    CASE WHEN o.delay_days IS NULL THEN NULL
         WHEN o.delay_days <= 0   THEN 1 ELSE 0 END AS is_on_time,
    CASE WHEN o.delay_days IS NULL THEN NULL
         WHEN o.delay_days > 0    THEN 1 ELSE 0 END AS is_late,
    CASE WHEN o.delay_days IS NULL THEN NULL
         WHEN o.delay_days <= 0   THEN 'On time or early'
         WHEN o.delay_days <= 3   THEN '1-3 days late'
         ELSE '4+ days late' END                    AS delay_bucket,
    o.is_delivered_without_date,
    o.is_canceled_with_delivery_date,
    o.is_date_inconsistent,
    o.has_no_items,
    o.has_no_payment
FROM orders_measured AS o
JOIN dim_customer     AS c  ON c.customer_id = o.customer_id
JOIN vw_month         AS m  ON m.month = o.order_month
LEFT JOIN items       AS i  ON i.order_id = o.order_id
LEFT JOIN payments    AS p  ON p.order_id = o.order_id
LEFT JOIN reviews     AS rv ON rv.order_id = o.order_id;


-- ---------------------------------------------------------------------
-- 4. vw_order_item: one row per order item line (112,650)
--    Item money plus the order's flags and order-level metrics.
--    Grain warning: is_late, delay_days and avg_review_score repeat on every
--    line of an order. Reduce to one row per order (or per seller and order)
--    before averaging them, otherwise big orders weigh more.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_order_item AS
SELECT
    i.order_id,
    i.order_item_id,
    i.product_id,
    p.product_category_name_english AS product_category,
    i.seller_id,
    s.seller_state,
    i.price,
    i.freight_value,
    o.order_month,
    o.is_partial_month,
    o.customer_state,
    o.is_counted_order,
    o.is_delivery_eligible,
    o.is_late,
    o.delay_days,
    o.avg_review_score
FROM fact_order_item AS i
JOIN vw_order    AS o ON o.order_id = i.order_id
JOIN dim_product AS p ON p.product_id = i.product_id
JOIN dim_seller  AS s ON s.seller_id = i.seller_id;


-- ---------------------------------------------------------------------
-- 5. vw_delivered_orders: one row per delivered order with a delivery date (96,470)
--    The source for delivery and review metrics and order_delivery_review.csv.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_delivered_orders AS
SELECT
    o.order_id,
    o.customer_unique_id,
    o.order_purchase_date                    AS purchase_date,
    o.order_month                            AS month,
    o.is_partial_month,
    o.customer_state,
    st.state_name,
    st.region,
    DATE(o.order_delivered_customer_date)    AS delivered_date,
    o.order_estimated_delivery_date          AS estimated_delivery_date,
    o.delivery_days,
    o.delay_days,
    o.delay_bucket,
    o.is_on_time,
    o.is_late,
    CASE o.is_on_time WHEN 1 THEN 'On time' ELSE 'Late' END AS on_time_label,
    o.review_count,
    o.avg_review_score,
    o.product_sales,
    o.freight_value,
    o.item_count,
    o.seller_count
FROM vw_order AS o
LEFT JOIN vw_brazil_state AS st ON st.state_code = o.customer_state
WHERE o.is_delivery_eligible = 1;


-- ---------------------------------------------------------------------
-- 6. vw_monthly_sales: one row per month on the spine (26)
--    Months without counted orders appear with 0 sales and an empty AOV.
--    unique_customers is distinct per month, so it cannot be summed across months.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_monthly_sales AS
WITH counted AS (
    SELECT
        order_month,
        COUNT(*)                           AS orders,
        SUM(product_sales)                 AS product_sales,
        SUM(freight_value)                 AS freight_value,
        COUNT(DISTINCT customer_unique_id) AS unique_customers,
        SUM(item_count)                    AS items_sold
    FROM vw_order
    WHERE is_counted_order = 1
    GROUP BY order_month
)
SELECT
    m.month,
    m.year_month_key,
    m.is_partial_month,
    CASE m.is_partial_month WHEN 1 THEN 'Partial month' ELSE 'Complete month' END AS month_status_label,
    COALESCE(c.orders, 0)                       AS orders,
    COALESCE(c.product_sales, 0)                AS product_sales,
    COALESCE(c.freight_value, 0)                AS freight_value,
    ROUND(c.product_sales / NULLIF(c.orders, 0), 2) AS aov,
    COALESCE(c.unique_customers, 0)             AS unique_customers,
    COALESCE(c.items_sold, 0)                   AS items_sold
FROM vw_month AS m
LEFT JOIN counted AS c ON c.order_month = m.month;


-- ---------------------------------------------------------------------
-- 7. vw_monthly_order_status: one row per month and order status that exists
--    ALL orders (the status chart shows every status).
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_monthly_order_status AS
SELECT
    order_month           AS month,
    is_partial_month,
    order_status,
    COUNT(*)              AS orders,
    SUM(is_counted_order) AS counted_orders
FROM vw_order
GROUP BY order_month, is_partial_month, order_status;


-- ---------------------------------------------------------------------
-- 8. vw_state_monthly_sales: one row per customer state and month that has sales
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_state_monthly_sales AS
SELECT
    o.customer_state,
    st.state_name,
    st.region,
    o.order_month          AS month,
    o.is_partial_month,
    COUNT(*)               AS orders,
    SUM(o.product_sales)   AS product_sales,
    SUM(o.freight_value)   AS freight_value
FROM vw_order AS o
LEFT JOIN vw_brazil_state AS st ON st.state_code = o.customer_state
WHERE o.is_counted_order = 1
GROUP BY o.customer_state, st.state_name, st.region, o.order_month, o.is_partial_month;


-- ---------------------------------------------------------------------
-- 9. vw_category_monthly: one row per product category and month that has sales
--    orders = orders containing the category. An order with two categories
--    counts in both, so orders cannot be summed across categories (sales can).
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_category_monthly AS
SELECT
    product_category,
    order_month              AS month,
    is_partial_month,
    SUM(price)               AS product_sales,
    SUM(freight_value)       AS freight_value,
    COUNT(*)                 AS items_sold,
    COUNT(DISTINCT order_id) AS orders
FROM vw_order_item
WHERE is_counted_order = 1
GROUP BY product_category, order_month, is_partial_month;


-- ---------------------------------------------------------------------
-- 10. vw_product_summary: one row per product with counted sales (32,729)
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_product_summary AS
SELECT
    product_id,
    product_category,
    RANK() OVER (ORDER BY SUM(price) DESC) AS sales_rank,
    SUM(price)                             AS product_sales,
    COUNT(*)                               AS items_sold,
    COUNT(DISTINCT order_id)               AS orders,
    ROUND(SUM(price) / COUNT(*), 2)        AS avg_price,
    SUM(freight_value)                     AS freight_value
FROM vw_order_item
WHERE is_counted_order = 1
GROUP BY product_id, product_category;


-- ---------------------------------------------------------------------
-- 11. vw_customer_summary: one row per real person (customer_unique_id), 94,983
--    RFM on counted orders. Snapshot = last counted order date + 1 day (2018-09-04).
--    State = state of the person's FIRST counted order.
--    Segments: architecture section 8.3 starting rules, approved unchanged.
--    High value: NTILE(5) finds the top-20% spend cut-off, then everyone at or
--    above it is flagged, so equal spenders always get the same flag.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_customer_summary AS
WITH
counted AS (
    SELECT
        customer_unique_id,
        customer_state,
        order_purchase_timestamp,
        order_month,
        product_sales,
        freight_value,
        ROW_NUMBER() OVER (PARTITION BY customer_unique_id
                           ORDER BY order_purchase_timestamp, order_id) AS order_seq
    FROM vw_order
    WHERE is_counted_order = 1
),
snapshot AS (
    SELECT DATE_ADD(DATE(MAX(order_purchase_timestamp)), INTERVAL 1 DAY) AS snapshot_date
    FROM counted
),
per_customer AS (
    SELECT
        customer_unique_id,
        MAX(CASE WHEN order_seq = 1 THEN customer_state END) AS customer_state,
        DATE(MIN(order_purchase_timestamp))                  AS first_order_date,
        DATE(MAX(order_purchase_timestamp))                  AS last_order_date,
        MIN(order_month)                                     AS cohort_month,
        COUNT(*)                                             AS orders,
        SUM(product_sales)                                   AS product_sales,
        SUM(freight_value)                                   AS freight_value
    FROM counted
    GROUP BY customer_unique_id
),
scored AS (
    SELECT
        pc.*,
        DATEDIFF(s.snapshot_date, pc.last_order_date) AS recency_days,
        NTILE(5) OVER (ORDER BY pc.product_sales DESC, pc.customer_unique_id) AS spend_quintile
    FROM per_customer AS pc
    CROSS JOIN snapshot AS s
),
cutoff AS (
    SELECT MIN(product_sales) AS high_value_cutoff
    FROM scored
    WHERE spend_quintile = 1
)
SELECT
    sc.customer_unique_id,
    sc.customer_state,
    st.state_name,
    st.region,
    sc.first_order_date,
    sc.last_order_date,
    sc.cohort_month,
    sc.orders,
    sc.product_sales,
    sc.freight_value,
    ROUND(sc.product_sales / sc.orders, 2) AS avg_order_value,
    sc.recency_days,
    CASE
        WHEN sc.orders >= 2 AND sc.recency_days <= 180 THEN 'Champions'
        WHEN sc.orders >= 2                            THEN 'Loyal'
        WHEN sc.recency_days <= 90                     THEN 'New'
        WHEN sc.recency_days <= 365                    THEN 'Cooling'
        ELSE 'Lapsed'
    END AS segment,
    sc.spend_quintile,
    CASE WHEN sc.product_sales >= co.high_value_cutoff THEN 1 ELSE 0 END AS is_high_value,
    CASE WHEN sc.product_sales >= co.high_value_cutoff THEN 'High value' ELSE 'Standard' END AS high_value_label,
    CASE WHEN sc.orders >= 2 THEN 1 ELSE 0 END AS is_repeat_customer,
    CASE WHEN sc.orders >= 2 THEN 'Repeat customer' ELSE 'One-time customer' END AS repeat_label
FROM scored AS sc
CROSS JOIN cutoff AS co
LEFT JOIN vw_brazil_state AS st ON st.state_code = sc.customer_state;


-- ---------------------------------------------------------------------
-- 12. vw_customer_cohorts: one row per cohort month and months since first order
--    Cohort month = month of a person's first counted order.
--    active_customers = people from the cohort with a counted order in that month.
--    Offsets with no active customers have no row.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_customer_cohorts AS
WITH
activity AS (                                -- one row per person and active month
    SELECT DISTINCT customer_unique_id, order_month
    FROM vw_order
    WHERE is_counted_order = 1
),
first_month AS (
    SELECT customer_unique_id, MIN(order_month) AS cohort_month
    FROM activity
    GROUP BY customer_unique_id
),
cohort_size AS (
    SELECT cohort_month, COUNT(*) AS cohort_size
    FROM first_month
    GROUP BY cohort_month
),
active AS (
    SELECT
        f.cohort_month,
        TIMESTAMPDIFF(MONTH, f.cohort_month, a.order_month) AS months_since_first_order,
        COUNT(*) AS active_customers
    FROM first_month AS f
    JOIN activity    AS a ON a.customer_unique_id = f.customer_unique_id
    GROUP BY f.cohort_month, months_since_first_order
)
SELECT
    a.cohort_month,
    m.is_partial_month AS is_partial_cohort,
    a.months_since_first_order,
    s.cohort_size,
    a.active_customers,
    ROUND(a.active_customers / s.cohort_size, 4) AS retention_rate
FROM active AS a
JOIN cohort_size AS s ON s.cohort_month = a.cohort_month
JOIN vw_month    AS m ON m.month = a.cohort_month;


-- ---------------------------------------------------------------------
-- 13. vw_seller_summary: one row per seller with counted sales (3,053)
--    Sales come from the seller's own items. Order-level metrics (late, delay,
--    review) are taken once per seller and order, so an order with two sellers
--    counts for both (decision 3). Late and review use delivered orders only,
--    because vw_order leaves them NULL otherwise.
--    meets_min_orders = 30 or more delivered orders (decision b).
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_seller_summary AS
WITH seller_orders AS (                      -- one row per seller and order
    SELECT
        seller_id,
        seller_state,
        order_id,
        is_delivery_eligible,
        is_late,
        delay_days,
        avg_review_score,
        SUM(price) AS sales,
        COUNT(*)   AS items
    FROM vw_order_item
    WHERE is_counted_order = 1
    GROUP BY seller_id, seller_state, order_id,
             is_delivery_eligible, is_late, delay_days, avg_review_score
)
SELECT
    so.seller_id,
    so.seller_state,
    st.state_name,
    st.region,
    SUM(so.sales)                                   AS product_sales,
    SUM(so.items)                                   AS items_sold,
    COUNT(*)                                        AS orders,
    SUM(so.is_delivery_eligible)                    AS delivered_orders,
    COALESCE(SUM(so.is_late), 0)                    AS late_orders,
    ROUND(AVG(so.is_late), 4)                       AS late_rate,
    ROUND(1 - AVG(so.is_late), 4)                   AS on_time_rate,
    ROUND(AVG(so.delay_days), 2)                    AS avg_delay_days,
    COUNT(so.avg_review_score)                      AS reviewed_orders,
    ROUND(AVG(so.avg_review_score), 2)              AS avg_review_score,
    RANK() OVER (ORDER BY SUM(so.sales) DESC)       AS sales_rank,
    CASE WHEN SUM(so.is_delivery_eligible) >= 30 THEN 1 ELSE 0 END AS meets_min_orders
FROM seller_orders AS so
LEFT JOIN vw_brazil_state AS st ON st.state_code = so.seller_state
GROUP BY so.seller_id, so.seller_state, st.state_name, st.region;
