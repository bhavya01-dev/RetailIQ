# SQL catalog: reporting layer, queries and exports

**Status: plan for Checkpoint A (Phase 3). Nothing below is built yet.** Results (rows, runtime, first rows) are added to section 2 after each query runs.

Metric definitions come from [architecture.md](architecture.md) section 8 and the Checkpoint 1 decisions in [dataset.md](dataset.md). The rules are written **once**, in the reporting views (section 1). Every query and export reads the views, so a rule cannot be applied differently in two places.

## 0. Rules applied (and decisions made at the start of Phase 3)

| Rule | Definition | Where it lives |
| --- | --- | --- |
| Counted order (sales metrics) | `order_status` not in (`canceled`, `unavailable`) **and** `has_no_items = 0`. 98,199 orders | `vw_order.is_counted_order` |
| Delivery and review metrics | `order_status = 'delivered'` **and** a customer delivery date exists. 96,470 orders | `vw_order.is_delivery_eligible`, `vw_delivered_orders` |
| Order status chart | All 99,441 orders, every status | `vw_monthly_order_status` |
| Product sales | `SUM(price)`, freight excluded | `vw_order.product_sales` |
| AOV | product sales ÷ counted orders (freight excluded) | summary views |
| Unique customers | `COUNT(DISTINCT customer_unique_id)` over counted orders. 94,983 people | summary views |
| Repeat customer rate | people with 2+ counted orders ÷ people with 1+ counted order. 2,887 ÷ 94,983 = 3.04% | `vw_customer_summary` |
| Review score per order | average of that order's review scores, so each order counts once | `vw_order.avg_review_score` |
| Delivery time | `DATEDIFF(delivered date, purchase date)` in **calendar days** | `vw_order.delivery_days` |
| Delivery delay | `DATEDIFF(delivered date, estimated date)` in **calendar days**; positive = late | `vw_order.delay_days` |
| On time | `delay_days <= 0` | `vw_order.is_on_time` |
| Delay bucket | `On time or early` (≤ 0), `1-3 days late`, `4+ days late` | `vw_order.delay_bucket` |
| Month of an order | month of `order_purchase_timestamp`, stored as a real date (first day of month), **also for delivery metrics** | `vw_order.order_month` |
| Partial month | see section 4 (to confirm) | `vw_month.is_partial_month` |
| RFM snapshot date | last **counted** order date + 1 day = **2018-09-04** | `vw_customer_summary` |

Decisions confirmed at the start of Phase 3 (they change numbers, so they were asked, not assumed):

1. **RFM snapshot** uses counted orders: 2018-09-04. The last order of any status is a canceled order on 2018-10-17. Using it would add 45 days of artificial recency to every customer.
2. **Days are calendar days** (`DATEDIFF` on dates). A parcel delivered at 15:00 on its estimated date is 0 days late, so it is on time.
3. **Multi-seller and multi-category orders count once for each seller or category they contain.** 1,278 orders have more than one seller and 786 have more than one category. Sales always come from each seller's or category's **own items**, so sales still add up to the exact total. Only order counts overlap, by about 1%.
4. **Monthly delivery metrics use the purchase month**, the same month key as every sales metric.

## 1. Reporting layer: `sql/07_reporting_views.sql`

Every view uses `CREATE OR REPLACE VIEW`, so the file can be re-run. Views are listed in dependency order.

**The key rule: items, payments and reviews are each aggregated to one row per order in their own CTE, and only then joined.** Joining the raw tables first would multiply rows. For example, an order with 3 items and 2 payments would give 6 rows, so its sales would be counted twice and its payments three times.

| # | View | Grain (one row per …) | Expected rows | Purpose |
| --- | --- | --- | ---: | --- |
| 1 | `vw_month` | calendar month 2016-09 to 2018-10 | 26 | Month spine with `month` (first day, DATE), `year_month_key` and `is_partial_month`. It is the only place the partial-month rule exists. |
| 2 | `vw_brazil_state` | Brazilian state | 27 | Code → readable state name and region (`SP` → `São Paulo`, `Sudeste`), for labels and Tableau maps |
| 3 | **`vw_order`** | **order** | **99,441** | **The key view.** Order attributes, `customer_unique_id` and `customer_state`, `order_month`, `is_partial_month`, `is_counted_order`, `is_delivery_eligible`. From the items CTE: `item_count`, `seller_count`, `product_sales`, `freight_value`. From the payments CTE: `payment_total`, `payment_count`. From the reviews CTE: `review_count`, `avg_review_score`. Delivery metrics (`delivery_days`, `delay_days`, `is_on_time`, `delay_bucket`) are filled only when `is_delivery_eligible = 1`, otherwise NULL. Quality flags are passed through. |
| 4 | `vw_order_item` | order item line | 112,650 | Each item with its English category, seller state, the order's month, counted flag, eligibility flag and on-time flag. Used for category, product and seller sales. |
| 5 | `vw_delivered_orders` | delivered order with a delivery date | 96,470 | `vw_order` filtered by `is_delivery_eligible = 1`. **The only source for delivery and review metrics.** |
| 6 | `vw_monthly_sales` | month | 26 | Counted orders, product sales, freight, AOV, unique customers and items sold. Built on the month spine, so months with no sales appear as 0. |
| 7 | `vw_monthly_order_status` | month × status | one per combination that exists | All orders, with `orders` and `counted_orders` |
| 8 | `vw_state_monthly_sales` | customer state × month | one per combination that exists | Counted orders, product sales, freight |
| 9 | `vw_category_monthly` | category × month | one per combination that exists | Product sales, freight, items sold, orders containing the category |
| 10 | `vw_product_summary` | product with counted sales | 32,729 | Sales, units, orders, average price, freight, sales rank |
| 11 | `vw_customer_summary` | `customer_unique_id` | 94,983 | First and last order date, cohort month, orders (F), product sales (M), recency days (R), segment, spend quintile, high-value flag, repeat flag, state |
| 12 | `vw_customer_cohorts` | cohort month × months since first order | one per combination that exists | Cohort size, active customers, retention rate |
| 13 | `vw_seller_summary` | seller with counted sales | 3,053 | Sales, items, orders, delivered orders, late orders, late rate, average delay, average review, sales rank, `meets_min_orders` |

How the views are tested (Step 2): each view's row count must equal the expected grain count above (computed independently from the base tables), and a `GROUP BY key HAVING COUNT(*) > 1` check must return no rows.

## 2. Query catalog (28 queries)

Each query has a header comment giving its ID, business question (BQ, from [architecture.md](architecture.md) section 2), result grain and assumptions. "Rows", "runtime" and "first 5 rows" are filled in after running.

### `sql/02_data_quality.sql`

| ID | Question | Result grain | Source | Techniques |
| --- | --- | --- | --- | --- |
| Q01 | Do MySQL row counts match the processed CSVs? | table | all 9 base tables | `UNION ALL` of `COUNT(*)`, expected value vs actual, `CASE` for PASS/FAIL |
| Q02 | Are there orphan keys in any FK relationship? | relationship | base tables | `LEFT JOIN … WHERE parent IS NULL` for all 7 FKs, `UNION ALL` |
| Q03 | How many delivered orders lack a delivery date, and how do date-inconsistency flags spread across statuses? | order status | `fact_order` | conditional aggregation (`SUM(flag)`), share of status |
| Q04 | How far do item sales (price + freight) differ from payment totals per order, and why? | gap bucket | `vw_order` | per-order gap, `CASE` buckets (exact match, rounding, payment higher, payment lower, no items, no payment), reconciles to 165,318.88 BRL |

### `sql/03_sales_analysis.sql` (BQ1)

| ID | Question | Result grain | Source | Techniques |
| --- | --- | --- | --- | --- |
| Q05 | Headline KPIs: product sales, freight, orders, AOV, unique customers | one row | `vw_order` | filtered aggregation, `COUNT(DISTINCT)` |
| Q06 | Monthly sales, orders and AOV | month | `vw_monthly_sales` | month spine, partial-month flag |
| Q07 | Month-over-month growth | month | `vw_monthly_sales` | `LAG()`, `NULLIF` against division by zero |
| Q08 | Cumulative sales by month | month | `vw_monthly_sales` | running total `SUM() OVER (ORDER BY month)` |
| Q09 | Order status mix by month | month × status | `vw_monthly_order_status` | share within month `SUM() OVER (PARTITION BY month)` |
| Q10 | Sales by customer state, share of total, rank | state | `vw_order`, `vw_brazil_state` | `SUM() OVER ()` share, `RANK()` |

### `sql/04_product_analysis.sql` (BQ2)

| ID | Question | Result grain | Source | Techniques |
| --- | --- | --- | --- | --- |
| Q11 | Which categories drive sales (Pareto)? | category | `vw_order_item` | share, cumulative share `SUM() OVER (ORDER BY sales DESC)`, `RANK()` |
| Q12 | Top 20 products by sales and units | product | `vw_product_summary` | ranking, `LIMIT` |
| Q13 | Category sales trend with a 3-month moving average (top 5 categories) | category × month | `vw_category_monthly` | CTE for top 5, `AVG() OVER (PARTITION BY … ROWS BETWEEN 2 PRECEDING AND CURRENT ROW)`, complete months only |
| Q14 | Which categories have the highest freight-to-price ratio? | category | `vw_order_item` | ratio of sums (not average of ratios), minimum item count |
| Q15 | Category price positioning: average price vs units sold | category | `vw_order_item` | `AVG`, `COUNT`, `CASE` price bands |

### `sql/05_customer_analysis.sql` (BQ3)

| ID | Question | Result grain | Source | Techniques |
| --- | --- | --- | --- | --- |
| Q16 | Repeat customer rate, overall and by state | state + total row | `vw_customer_summary` | `GROUP BY … WITH ROLLUP`, conditional count |
| Q17 | How many orders does a customer place? | order count | `vw_customer_summary` | distribution, share `SUM() OVER ()` |
| Q18 | RFM base table | `customer_unique_id` | `vw_customer_summary` | recency from the fixed snapshot date, frequency, monetary |
| Q19 | RFM segment and high-value flag per customer | `customer_unique_id` | `vw_customer_summary` | `CASE` segments and `NTILE(5)`, both defined in the view; the query lists and checks them |
| Q20 | Segment summary: customers, share of sales, average spend | segment | `vw_customer_summary` | `GROUP BY`, `SUM() OVER ()` share |
| Q21 | Monthly cohort retention | cohort month × months since first order | `vw_customer_cohorts` | cohort CTE, `TIMESTAMPDIFF(MONTH …)`, conditional-aggregation pivot of months 0 to 6 |

### `sql/06_seller_delivery_analysis.sql` (BQ4, BQ5, BQ6)

| ID | Question | Result grain | Source | Techniques |
| --- | --- | --- | --- | --- |
| Q22 | Seller ranking: sales, orders, average review, late rate (min 30 orders) | seller | `vw_seller_summary` | `RANK()`, minimum order filter |
| Q23 | How concentrated are sales among sellers? | seller decile | `vw_seller_summary` | `NTILE(10)`, share of the top 10% |
| Q24 | Delay distribution and on-time rate, by month and overall | month + total row | `vw_delivered_orders` | conditional aggregation per bucket, `WITH ROLLUP` |
| Q25 | On-time rate and average delay by customer state | state | `vw_delivered_orders` | `GROUP BY`, `RANK()` by on-time rate |
| Q26 | Do late deliveries get lower review scores? | delay bucket | `vw_delivered_orders` | average of **per-order** scores, share of 1–2 star orders |
| Q27 | Which sellers have the worst late rates? | seller | `vw_seller_summary` | minimum order filter, `ORDER BY` late rate |
| Q28 | Which categories have the highest late-delivery rate? | category | `vw_order_item` | distinct category-order pairs first (CTE), then rate; minimum order count |

## 3. Export plan: `data/dashboard_exports/`

Written by `src/03_export_csv.py`, one view to one file. Dates are ISO `YYYY-MM-DD`, flags are 0/1 with a readable label column, NULL becomes an empty cell, and column names are snake_case. `month` is always the first day of the month as a real date.

| File | Grain | Source view | Dashboard | Columns |
| --- | --- | --- | --- | --- |
| `exec_monthly_sales.csv` | month (26) | `vw_monthly_sales` | 1 Executive | `month`, `year_month`, `is_partial_month`, `month_status_label`, `orders`, `product_sales`, `freight_value`, `aov`, `unique_customers`, `items_sold` |
| `order_status_summary.csv` | month × status | `vw_monthly_order_status` | 1 Executive | `month`, `is_partial_month`, `order_status`, `orders`, `counted_orders` |
| `sales_by_state.csv` | customer state × month | `vw_state_monthly_sales` | 1 Executive | `customer_state`, `state_name`, `region`, `month`, `is_partial_month`, `orders`, `product_sales`, `freight_value` |
| `category_monthly.csv` | category × month | `vw_category_monthly` | 2 Product | `product_category`, `month`, `is_partial_month`, `product_sales`, `freight_value`, `items_sold`, `orders` |
| `top_products.csv` | product (32,729) | `vw_product_summary` | 2 Product | `product_id`, `product_category`, `sales_rank`, `product_sales`, `items_sold`, `orders`, `avg_price`, `freight_value` |
| `customer_summary.csv` | `customer_unique_id` (94,983) | `vw_customer_summary` | 3 Customer | `customer_unique_id`, `customer_state`, `state_name`, `region`, `first_order_date`, `last_order_date`, `cohort_month`, `orders`, `product_sales`, `freight_value`, `avg_order_value`, `recency_days`, `segment`, `spend_quintile`, `is_high_value`, `high_value_label`, `is_repeat_customer`, `repeat_label` |
| `customer_cohorts.csv` | cohort month × months since first order | `vw_customer_cohorts` | 3 Customer | `cohort_month`, `is_partial_cohort`, `months_since_first_order`, `cohort_size`, `active_customers`, `retention_rate` |
| `seller_summary.csv` | seller (3,053) | `vw_seller_summary` | 4 Seller and delivery | `seller_id`, `seller_state`, `state_name`, `region`, `product_sales`, `items_sold`, `orders`, `delivered_orders`, `late_orders`, `late_rate`, `on_time_rate`, `avg_delay_days`, `reviewed_orders`, `avg_review_score`, `sales_rank`, `meets_min_orders` |
| `order_delivery_review.csv` | delivered order with a delivery date (96,470) | `vw_delivered_orders` | 4 Seller and delivery | `order_id`, `purchase_date`, `month`, `is_partial_month`, `customer_state`, `state_name`, `region`, `delivered_date`, `estimated_delivery_date`, `delivery_days`, `delay_days`, `delay_bucket`, `is_on_time`, `on_time_label`, `review_count`, `avg_review_score`, `product_sales`, `freight_value`, `item_count`, `seller_count` |

Notes for Tableau:
- **Do not join exports to each other inside Tableau.** Each one is already aggregated at its own grain (architecture section 5.2).
- `orders` in `category_monthly.csv` and `seller_summary.csv` **cannot be summed** across categories or sellers, because an order with two categories is counted in both (decision 3). Their `product_sales` **can** be summed, and it adds up to the exact total.
- `top_products.csv` holds **all** products with sales, plus a rank. Tableau shows the top N through a filter or parameter, so the dashboard is not limited to a fixed 20.

## 4. Partial-month rule (to confirm)

Counted orders per month at the edges of the data:

| Month | All orders | Counted orders | First and last purchase day | Proposed `is_partial_month` |
| --- | ---: | ---: | --- | :---: |
| 2016-09 | 4 | 2 | 4th to 15th | **1** |
| 2016-10 | 324 | 290 | 2nd to 22nd | **1** |
| 2016-11 | 0 | 0 | no orders | **1** |
| 2016-12 | 1 | 1 | 23rd only | **1** |
| 2017-01 | 800 | 787 | 5th to 31st | 0 |
| 2017-02 to 2018-07 | 1,780 to 7,544 | | whole month | 0 |
| 2018-08 | 6,512 | 6,421 | 1st to 31st | 0 |
| 2018-09 | 16 | 1 | 3rd to 29th, 15 canceled | **1** |
| 2018-10 | 4 | 0 | 1st to 17th, all canceled | **1** |

**Proposal:** `is_partial_month = 0` for the 20 months **2017-01 to 2018-08**, and `1` for the other 6 months in the data range (2016-09 to 2016-12, 2018-09 and 2018-10). This matches the trend window already stated in the README and dataset.md.

- **2017-01 stays complete.** It is low (787 orders) because the business was ramping up, but it has orders from the 5th onwards. It is a real starting month, not a cut-off. Its month-over-month growth into February (×2.2) is ramp-up, and the findings will say so.
- **2018-08 stays complete.** It has orders on every day. The delivery metrics are only slightly right-censored: 98.9% of its counted orders are delivered, against 98.8% in July 2018.
- **Months with no counted orders still appear as rows** in `exec_monthly_sales.csv`: 2016-11 (no orders at all) and 2018-10 (only canceled orders). Their sales are 0 and their AOV is empty. This way the time axis has no hidden gaps, and both rows are flagged partial. The other monthly exports only contain combinations that have data.

## 5. Customer segment rules (distribution to review before finalising)

Recency is measured from the snapshot date 2018-09-04, using counted orders only.

**Orders per customer:** 92,096 people bought once, 2,651 twice, 188 three times, and 48 four or more times (maximum 16).

**Recency of each customer's last order (days before the snapshot):**

| Recency | One-time buyers | Repeat buyers |
| --- | ---: | ---: |
| 0–30 | 5,061 | 164 |
| 31–90 | 12,013 | 423 |
| 91–180 | 19,034 | 626 |
| 181–365 | 34,512 | 1,124 |
| 366–540 | 18,003 | 475 |
| 541+ | 3,473 | 75 |

**The architecture's starting rules (section 8.3), applied unchanged:**

| Segment | Rule | Customers | Share | Sales (BRL) | Avg spend |
| --- | --- | ---: | ---: | ---: | ---: |
| Champions | 2+ orders, last order ≤ 180 days ago | 1,213 | 1.3% | 326,162 | 268.89 |
| Loyal | 2+ orders, last order > 180 days ago | 1,674 | 1.8% | 424,307 | 253.47 |
| New | 1 order, ≤ 90 days ago | 17,074 | 18.0% | 2,344,285 | 137.30 |
| Cooling | 1 order, 91–365 days ago | 53,546 | 56.4% | 7,408,050 | 138.35 |
| Lapsed | 1 order, > 365 days ago | 21,476 | 22.6% | 2,991,597 | 139.30 |

**Proposal: keep the starting thresholds unchanged.** Each segment is large enough to report on, the repeat segments split almost evenly (1,213 vs 1,674), and repeat customers spend about twice as much on average. Tuning the cut-offs would not change the story, which is that 97% of customers buy once.

**High-value flag (top 20% by spend):** `NTILE(5)` over total product sales puts the cut-off at **179.90 BRL**. Customers with exactly 179.90 fall on both sides of it, because NTILE splits ties arbitrarily. **Proposal:** use NTILE to find the cut-off, then flag **everyone at or above it** (`spend >= 179.90`). Two people who spent the same amount then always get the same flag, and the group is very slightly more than 20%. `spend_quintile` (1 = top) is exported too.

## 6. Other choices to confirm

| # | Choice | Proposal | Why |
| --- | --- | --- | --- |
| a | State of a customer who ordered from 2 states (37 people) | state of their **first** counted order | Matches the cohort logic (first order) and keeps one row per person |
| b | Minimum size for seller rankings (Q22, Q27, `meets_min_orders`) | **30 delivered orders** (627 sellers qualify) | Late rate and review need delivered orders, so the minimum is counted on the same base |
| c | Minimum size for category late-rate ranking (Q28) | **100 delivered orders** | Categories are bigger than sellers; this removes tiny categories with noisy rates |
| d | `top_products.csv` content | all 32,729 sold products with `sales_rank` | Tableau filters to the top N; the export stays reusable |
