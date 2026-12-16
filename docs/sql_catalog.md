# SQL catalog: reporting layer, queries and exports

**Status: plan approved at Checkpoint A. Views built and tested (`python src/04_validate.py --views`), and all 28 queries run, with results at the end of section 2 (Checkpoint B).**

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

### Independent pandas check (Q05, Q06, Q16)

The script reads `data/processed/*.csv` with pandas, applies the metric rules written out again in Python, and sums money as exact `Decimal`. It uses no SQL and no views.

| Check | pandas (CSV) | MySQL (views) | Match |
| --- | --- | --- | :---: |
| Q05 product sales | 13,494,400.74 | 13,494,400.74 | ✅ |
| Q05 freight | 2,241,126.29 | 2,241,126.29 | ✅ |
| Q05 orders | 98,199 | 98,199 | ✅ |
| Q05 AOV | 137.42 | 137.42 | ✅ |
| Q05 unique customers | 94,983 | 94,983 | ✅ |
| Q06 orders, sales and customers in every month with orders | 24 months | 24 months, 0 differences | ✅ |
| Q16 repeat rate | 2,887 / 94,983 = 3.04% | 2,887 / 94,983 = 3.04% | ✅ |
| Q16 customers and repeaters per state | 27 states | 27 identical | ✅ |

### Results of every query

<!-- query-results:start -->
Generated by `python src/run_queries.py --update-catalog`. Runtimes are single runs on the development Mac (MySQL 9.6) and vary by a few tenths of a second.

| ID | Rows | Runtime (s) | Query |
| --- | ---: | ---: | --- |
| Q01 | 9 | 0.08 | Row counts per table versus the processed CSV expectations |
| Q02 | 7 | 0.91 | Orphan-key checks across every foreign-key relationship |
| Q03 | 8 | 0.18 | Missing delivery dates and date-inconsistency flags by order status |
| Q04 | 6 | 1.86 | Item sales versus payment totals per order: size and cause of the gap |
| Q05 | 1 | 1.77 | Headline KPIs |
| Q06 | 26 | 1.85 | Monthly sales, orders and AOV, with the partial-month flag |
| Q07 | 20 | 1.85 | Month-over-month growth |
| Q08 | 26 | 1.85 | Cumulative sales by month |
| Q09 | 136 | 1.73 | Order status distribution by month |
| Q10 | 27 | 1.81 | Sales by customer state, share of total and rank |
| Q11 | 74 | 3.49 | Top categories by sales, with share and cumulative share (Pareto) |
| Q12 | 20 | 2.53 | Top 20 products by sales, with their rank by units |
| Q13 | 100 | 7.33 | Monthly sales of the top 5 categories with a 3-month moving average |
| Q14 | 54 | 3.56 | Freight-to-price ratio by category |
| Q15 | 54 | 3.44 | Category average price versus units sold (price positioning) |
| Q16 | 28 | 2.89 | Repeat customer rate, overall and by state |
| Q17 | 9 | 2.90 | Distribution of orders per customer |
| Q18 | 94,983 | 3.13 | RFM base table |
| Q19 | 94,983 | 3.12 | Segment and high-value flag per customer |
| Q20 | 5 | 2.92 | Segment summary: customers, share of sales, average spend |
| Q21 | 20 | 2.32 | Monthly cohort retention (months 1 to 6 after the first order) |
| Q22 | 627 | 4.59 | Seller ranking: sales, orders, average review, late-delivery rate |
| Q23 | 10 | 4.48 | Seller concentration: share of sales from the top 10% of sellers |
| Q24 | 24 | 1.98 | Delivery delay distribution and on-time rate, by month and overall |
| Q25 | 27 | 1.95 | On-time rate and average delay by customer state |
| Q26 | 3 | 1.87 | Average review score by delay bucket |
| Q27 | 15 | 4.48 | Sellers with the worst late-delivery rates |
| Q28 | 52 | 4.02 | Categories with the highest late-delivery rate |

#### Q01 Row counts per table versus the processed CSV expectations

`sql/02_data_quality.sql`: 9 rows in 0.08 s. First 5 rows:

| table_name | expected_from | expected_rows | actual_rows | status |
| --- | --- | --- | --- | --- |
| dim_customer | customers | 99,441 | 99,441 | PASS |
| dim_date | built by loader | 1,096 | 1,096 | PASS |
| dim_product | products | 32,951 | 32,951 | PASS |
| dim_seller | sellers | 3,095 | 3,095 | PASS |
| etl_quality_log | etl_quality_log.csv | 43 | 43 | PASS |

#### Q02 Orphan-key checks across every foreign-key relationship

`sql/02_data_quality.sql`: 7 rows in 0.91 s. First 5 rows:

| relationship | child_rows | orphan_rows |
| --- | --- | --- |
| fact_order.customer_id -> dim_customer | 99,441 | 0 |
| fact_order.order_purchase_date -> dim_date | 99,441 | 0 |
| fact_order_item.order_id -> fact_order | 112,650 | 0 |
| fact_order_item.product_id -> dim_product | 112,650 | 0 |
| fact_order_item.seller_id -> dim_seller | 112,650 | 0 |

#### Q03 Missing delivery dates and date-inconsistency flags by order status

`sql/02_data_quality.sql`: 8 rows in 0.18 s. First 5 rows:

| order_status | orders | missing_delivery_date | flag_delivered_without_date | flag_canceled_with_delivery_date | flag_date_inconsistent | date_inconsistent_pct | usable_for_delivery_metrics |
| --- | --- | --- | --- | --- | --- | --- | --- |
| delivered | 96,478 | 8 | 8 | 0 | 1,373 | 1.42 | 96,470 |
| shipped | 1,107 | 1,107 | 0 | 0 | 9 | 0.81 | 0 |
| canceled | 625 | 619 | 0 | 6 | 0 | 0.00 | 0 |
| unavailable | 609 | 609 | 0 | 0 | 0 | 0.00 | 0 |
| invoiced | 314 | 314 | 0 | 0 | 0 | 0.00 | 0 |

#### Q04 Item sales versus payment totals per order: size and cause of the gap

`sql/02_data_quality.sql`: 6 rows in 1.86 s. First 5 rows:

| bucket | orders | total_gap_brl | avg_gap_brl | share_of_orders_pct |
| --- | --- | --- | --- | --- |
| 1 No items, payment only | 775 | 162,591.95 | 209.80 | 0.78 |
| 2 Items, no payment record | 1 | -143.46 | -143.46 | 0.00 |
| 3 Match within 1 cent | 98,362 | -0.67 | 0.00 | 98.91 |
| 4 Payment higher than items | 264 | 3,070.14 | 11.63 | 0.27 |
| 5 Payment lower than items | 39 | -199.08 | -5.10 | 0.04 |

#### Q05 Headline KPIs

`sql/03_sales_analysis.sql`: 1 rows in 1.77 s. First 1 rows:

| product_sales | freight_value | orders | aov | unique_customers | items_sold | items_per_order |
| --- | --- | --- | --- | --- | --- | --- |
| 13,494,400.74 | 2,241,126.29 | 98,199 | 137.42 | 94,983 | 112,101 | 1.142 |

#### Q06 Monthly sales, orders and AOV, with the partial-month flag

`sql/03_sales_analysis.sql`: 26 rows in 1.85 s. First 5 rows:

| month | is_partial_month | orders | product_sales | freight_value | aov | unique_customers |
| --- | --- | --- | --- | --- | --- | --- |
| 2016-09-01 | 1 | 2 | 207.86 | 71.83 | 103.93 | 2 |
| 2016-10-01 | 1 | 290 | 44,507.30 | 6,847.22 | 153.47 | 287 |
| 2016-11-01 | 1 | 0 | 0.00 | 0.00 |  | 0 |
| 2016-12-01 | 1 | 1 | 10.90 | 8.72 | 10.90 | 1 |
| 2017-01-01 | 0 | 787 | 120,098.27 | 16,845.19 | 152.60 | 753 |

#### Q07 Month-over-month growth

`sql/03_sales_analysis.sql`: 20 rows in 1.85 s. First 5 rows:

| month | product_sales | prev_sales | sales_growth_pct | orders | orders_growth_pct |
| --- | --- | --- | --- | --- | --- |
| 2017-01-01 | 120,098.27 | 10.90 |  | 787 |  |
| 2017-02-01 | 244,959.35 | 120,098.27 | 103.97 | 1,718 | 118.30 |
| 2017-03-01 | 368,341.32 | 244,959.35 | 50.37 | 2,617 | 52.33 |
| 2017-04-01 | 353,842.98 | 368,341.32 | -3.94 | 2,377 | -9.17 |
| 2017-05-01 | 503,159.19 | 353,842.98 | 42.20 | 3,640 | 53.13 |

#### Q08 Cumulative sales by month

`sql/03_sales_analysis.sql`: 26 rows in 1.85 s. First 5 rows:

| month | is_partial_month | product_sales | cumulative_sales | cumulative_share_pct |
| --- | --- | --- | --- | --- |
| 2016-09-01 | 1 | 207.86 | 207.86 | 0.00 |
| 2016-10-01 | 1 | 44,507.30 | 44,715.16 | 0.33 |
| 2016-11-01 | 1 | 0.00 | 44,715.16 | 0.33 |
| 2016-12-01 | 1 | 10.90 | 44,726.06 | 0.33 |
| 2017-01-01 | 0 | 120,098.27 | 164,824.33 | 1.22 |

#### Q09 Order status distribution by month

`sql/03_sales_analysis.sql`: 136 rows in 1.73 s. First 5 rows:

| month | is_partial_month | order_status | orders | share_of_month_pct | counted_orders |
| --- | --- | --- | --- | --- | --- |
| 2016-09-01 | 1 | canceled | 2 | 50.00 | 0 |
| 2016-09-01 | 1 | shipped | 1 | 25.00 | 1 |
| 2016-09-01 | 1 | delivered | 1 | 25.00 | 1 |
| 2016-10-01 | 1 | delivered | 265 | 81.79 | 265 |
| 2016-10-01 | 1 | canceled | 24 | 7.41 | 0 |

#### Q10 Sales by customer state, share of total and rank

`sql/03_sales_analysis.sql`: 27 rows in 1.81 s. First 5 rows:

| sales_rank | customer_state | state_name | region | orders | product_sales | sales_share_pct | aov | unique_customers |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | SP | São Paulo | Sudeste | 41,125 | 5,163,867.22 | 38.27 | 125.57 | 39,747 |
| 2 | RJ | Rio de Janeiro | Sudeste | 12,697 | 1,811,623.42 | 13.43 | 142.68 | 12,241 |
| 3 | MG | Minas Gerais | Sudeste | 11,496 | 1,573,508.20 | 11.66 | 136.87 | 11,134 |
| 4 | RS | Rio Grande do Sul | Sul | 5,415 | 742,559.78 | 5.50 | 137.13 | 5,233 |
| 5 | PR | Paraná | Sul | 4,982 | 676,883.06 | 5.02 | 135.87 | 4,824 |

#### Q11 Top categories by sales, with share and cumulative share (Pareto)

`sql/04_product_analysis.sql`: 74 rows in 3.49 s. First 5 rows:

| sales_rank | product_category | product_sales | items_sold | orders | sales_share_pct | cumulative_share_pct |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | health_beauty | 1,255,695.13 | 9,634 | 8,800 | 9.31 | 9.31 |
| 2 | watches_gifts | 1,198,185.21 | 5,970 | 5,604 | 8.88 | 18.18 |
| 3 | bed_bath_table | 1,035,964.06 | 11,097 | 9,399 | 7.68 | 25.86 |
| 4 | sports_leisure | 979,740.92 | 8,590 | 7,673 | 7.26 | 33.12 |
| 5 | computers_accessories | 904,322.02 | 7,781 | 6,654 | 6.70 | 39.82 |

#### Q12 Top 20 products by sales, with their rank by units

`sql/04_product_analysis.sql`: 20 rows in 2.53 s. First 5 rows:

| sales_rank | units_rank | product_id | product_category | product_sales | items_sold | orders | avg_price |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | 15 | bb50f2e236e5eea0100680137654686c | health_beauty | 63,885.00 | 195 | 187 | 327.62 |
| 2 | 22 | 6cdd53843498f92890544667809f1595 | health_beauty | 54,730.20 | 156 | 151 | 350.83 |
| 3 | 296 | d6160fb7873f184099d9bc95e30376af | computers | 48,899.34 | 35 | 35 | 1,397.12 |
| 4 | 7 | d1c427060a0f73f6b889a5c7c61f2ac4 | computers_accessories | 46,916.51 | 341 | 321 | 137.59 |
| 5 | 2 | 99a4788cb24856965c36a24e339b6058 | bed_bath_table | 42,938.66 | 487 | 466 | 88.17 |

#### Q13 Monthly sales of the top 5 categories with a 3-month moving average

`sql/04_product_analysis.sql`: 100 rows in 7.33 s. First 5 rows:

| product_category | month | product_sales | moving_avg_3m |
| --- | --- | --- | --- |
| bed_bath_table | 2017-01-01 | 3,960.16 |  |
| bed_bath_table | 2017-02-01 | 16,200.83 |  |
| bed_bath_table | 2017-03-01 | 25,773.02 | 15,311.34 |
| bed_bath_table | 2017-04-01 | 24,347.69 | 22,107.18 |
| bed_bath_table | 2017-05-01 | 33,318.55 | 27,813.09 |

#### Q14 Freight-to-price ratio by category

`sql/04_product_analysis.sql`: 54 rows in 3.56 s. First 5 rows:

| product_category | items_sold | product_sales | freight_value | freight_to_price_pct | avg_item_price | avg_item_freight |
| --- | --- | --- | --- | --- | --- | --- |
| christmas_supplies | 152 | 8,787.83 | 3,221.36 | 36.66 | 57.81 | 21.19 |
| signaling_and_security | 199 | 21,509.23 | 6,507.82 | 30.26 | 108.09 | 32.70 |
| food_drink | 276 | 15,119.48 | 4,488.62 | 29.69 | 54.78 | 16.26 |
| electronics | 2,755 | 157,079.54 | 46,337.23 | 29.50 | 57.02 | 16.82 |
| furniture_living_room | 501 | 68,638.56 | 17,918.74 | 26.11 | 137.00 | 35.77 |

#### Q15 Category average price versus units sold (price positioning)

`sql/04_product_analysis.sql`: 54 rows in 3.44 s. First 5 rows:

| product_category | avg_item_price | price_band | items_sold | units_rank | product_sales | sales_rank |
| --- | --- | --- | --- | --- | --- | --- |
| bed_bath_table | 93.36 | 2 Mid (50 to 100) | 11,097 | 1 | 1,035,964.06 | 3 |
| health_beauty | 130.34 | 3 Upper (100 to 200) | 9,634 | 2 | 1,255,695.13 | 1 |
| sports_leisure | 114.06 | 3 Upper (100 to 200) | 8,590 | 3 | 979,740.92 | 4 |
| furniture_decor | 87.67 | 2 Mid (50 to 100) | 8,298 | 4 | 727,465.05 | 6 |
| computers_accessories | 116.22 | 3 Upper (100 to 200) | 7,781 | 5 | 904,322.02 | 5 |

#### Q16 Repeat customer rate, overall and by state

`sql/05_customer_analysis.sql`: 28 rows in 2.89 s. First 5 rows:

| state | customers | repeat_customers | repeat_rate_pct |
| --- | --- | --- | --- |
| ALL | 94,983 | 2,887 | 3.04 |
| SP | 39,736 | 1,247 | 3.14 |
| RJ | 12,237 | 413 | 3.38 |
| MG | 11,131 | 332 | 2.98 |
| RS | 5,232 | 163 | 3.12 |

#### Q17 Distribution of orders per customer

`sql/05_customer_analysis.sql`: 9 rows in 2.90 s. First 5 rows:

| orders_per_customer | customers | customer_share_pct | product_sales | sales_share_pct |
| --- | --- | --- | --- | --- |
| 1 | 92,096 | 96.96 | 12,743,932.31 | 94.44 |
| 2 | 2,651 | 2.79 | 650,963.95 | 4.82 |
| 3 | 188 | 0.20 | 68,111.18 | 0.50 |
| 4 | 29 | 0.03 | 19,165.61 | 0.14 |
| 5 | 9 | 0.01 | 5,616.54 | 0.04 |

#### Q18 RFM base table

`sql/05_customer_analysis.sql`: 94,983 rows in 3.13 s. First 5 rows:

| customer_unique_id | last_order_date | snapshot_date | recency_days | frequency | monetary |
| --- | --- | --- | --- | --- | --- |
| 0a0a92112bd4c708ca5fde585afaa872 | 2017-09-29 | 2018-09-04 | 340 | 1 | 13,440.00 |
| da122df9eeddfedc1dc1f5349a1a690c | 2017-04-01 | 2018-09-04 | 521 | 2 | 7,388.00 |
| 763c8b1c9c68a0229c42c9fc6f662b93 | 2018-07-15 | 2018-09-04 | 51 | 1 | 7,160.00 |
| dc4802a71eae9be1dd28f5d788ceb526 | 2017-02-12 | 2018-09-04 | 569 | 1 | 6,735.00 |
| 459bef486812aa25204be022145caa62 | 2018-07-25 | 2018-09-04 | 41 | 1 | 6,729.00 |

#### Q19 Segment and high-value flag per customer

`sql/05_customer_analysis.sql`: 94,983 rows in 3.12 s. First 5 rows:

| customer_unique_id | recency_days | orders | product_sales | segment | spend_quintile | is_high_value |
| --- | --- | --- | --- | --- | --- | --- |
| c8460e4251689ba205045f3ea17884a1 | 27 | 4 | 4,080.00 | Champions | 1 | 1 |
| 7b0eaf68a16e4808e5388c67345033c9 | 108 | 2 | 2,238.42 | Champions | 1 | 1 |
| 6ddbc64bd04d40f7768ff088d94cbeb8 | 148 | 2 | 2,108.00 | Champions | 1 | 1 |
| 906a8a4ec9f3d4c3e64fa6d1c4fe6009 | 46 | 2 | 1,835.00 | Champions | 1 | 1 |
| 0341bbd5c969923a0f801b9e2d10a7b8 | 97 | 2 | 1,828.44 | Champions | 1 | 1 |

#### Q20 Segment summary: customers, share of sales, average spend

`sql/05_customer_analysis.sql`: 5 rows in 2.92 s. First 5 rows:

| segment | customers | customer_share_pct | product_sales | sales_share_pct | avg_spend | avg_orders | avg_recency_days | high_value_pct |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Champions | 1,213 | 1.28 | 326,161.87 | 2.42 | 268.89 | 2.16 | 93 | 52.5 |
| Loyal | 1,674 | 1.76 | 424,306.56 | 3.14 | 253.47 | 2.08 | 325 | 49.3 |
| New | 17,074 | 17.98 | 2,344,285.00 | 17.37 | 137.30 | 1.00 | 48 | 18.8 |
| Cooling | 53,546 | 56.37 | 7,408,050.18 | 54.90 | 138.35 | 1.00 | 219 | 19.2 |
| Lapsed | 21,476 | 22.61 | 2,991,597.13 | 22.17 | 139.30 | 1.00 | 466 | 19.7 |

#### Q21 Monthly cohort retention (months 1 to 6 after the first order)

`sql/05_customer_analysis.sql`: 20 rows in 2.32 s. First 5 rows:

| cohort_month | cohort_size | m1_pct | m2_pct | m3_pct | m4_pct | m5_pct | m6_pct |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 2017-01-01 | 752 | 0.40 | 0.27 | 0.13 | 0.40 | 0.13 | 0.40 |
| 2017-02-01 | 1,690 | 0.24 | 0.30 | 0.12 | 0.41 | 0.12 | 0.24 |
| 2017-03-01 | 2,571 | 0.51 | 0.35 | 0.39 | 0.35 | 0.16 | 0.16 |
| 2017-04-01 | 2,325 | 0.60 | 0.22 | 0.17 | 0.30 | 0.26 | 0.34 |
| 2017-05-01 | 3,541 | 0.48 | 0.48 | 0.40 | 0.31 | 0.34 | 0.42 |

#### Q22 Seller ranking: sales, orders, average review, late-delivery rate

`sql/06_seller_delivery_analysis.sql`: 627 rows in 4.59 s. First 5 rows:

| rank_among_qualified | rank_among_all_sellers | seller_id | seller_state | product_sales | orders | delivered_orders | avg_review_score | late_rate_pct | avg_delay_days |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | 1 | 4869f7a5dfa277a7dca6462dcf3b52b2 | SP | 229,237.63 | 1,131 | 1,124 | 4.15 | 10.50 | -11.10 |
| 2 | 2 | 53243585a1d6dc2643021fd1853d8905 | BA | 222,776.05 | 358 | 348 | 4.19 | 3.45 | -11.48 |
| 3 | 3 | 4a3ca9315b744ce9f8e9374361493884 | SP | 200,326.12 | 1,804 | 1,772 | 3.85 | 9.71 | -9.53 |
| 4 | 4 | fa1c13f2614d7b5c4749cbc52fecda94 | SP | 192,842.13 | 584 | 578 | 4.37 | 9.17 | -10.31 |
| 5 | 5 | 7c67e1448b00f6e969d365cea6b010ab | SP | 187,923.89 | 982 | 973 | 3.50 | 9.15 | -11.38 |

#### Q23 Seller concentration: share of sales from the top 10% of sellers

`sql/06_seller_delivery_analysis.sql`: 10 rows in 4.48 s. First 5 rows:

| sales_decile | sellers | product_sales | min_seller_sales | sales_share_pct | cumulative_share_pct |
| --- | --- | --- | --- | --- | --- |
| 1 | 306 | 9,108,736.71 | 9,478.30 | 67.50 | 67.50 |
| 2 | 306 | 2,039,171.22 | 4,501.99 | 15.11 | 82.61 |
| 3 | 306 | 1,032,339.25 | 2,419.00 | 7.65 | 90.26 |
| 4 | 305 | 550,417.04 | 1,349.10 | 4.08 | 94.34 |
| 5 | 305 | 327,304.49 | 822.58 | 2.43 | 96.77 |

#### Q24 Delivery delay distribution and on-time rate, by month and overall

`sql/06_seller_delivery_analysis.sql`: 24 rows in 1.98 s. First 5 rows:

| purchase_month | is_partial_month | delivered_orders | on_time_pct | late_1_3_days_pct | late_4_plus_days_pct | avg_delay_days | avg_delivery_days |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 2016-09-01 | 1 | 1 | 0.00 | 0.00 | 100.00 | 36.00 | 55.00 |
| 2016-10-01 | 1 | 265 | 99.25 | 0.38 | 0.38 | -36.68 | 19.63 |
| 2016-12-01 | 1 | 1 | 100.00 | 0.00 | 0.00 | -22.00 | 5.00 |
| 2017-01-01 | 0 | 750 | 97.07 | 0.40 | 2.53 | -27.41 | 12.75 |
| 2017-02-01 | 0 | 1,653 | 97.04 | 0.42 | 2.54 | -19.20 | 13.30 |

#### Q25 On-time rate and average delay by customer state

`sql/06_seller_delivery_analysis.sql`: 27 rows in 1.95 s. First 5 rows:

| worst_on_time_rank | customer_state | state_name | region | delivered_orders | on_time_pct | late_4_plus_days_pct | avg_delay_days | avg_delivery_days |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | AL | Alagoas | Nordeste | 397 | 78.59 | 17.38 | -8.71 | 24.50 |
| 2 | MA | Maranhão | Nordeste | 717 | 82.57 | 12.83 | -9.57 | 21.51 |
| 3 | SE | Sergipe | Nordeste | 335 | 84.78 | 12.84 | -10.02 | 21.46 |
| 4 | PI | Piauí | Nordeste | 476 | 86.13 | 9.87 | -11.31 | 19.40 |
| 5 | CE | Ceará | Nordeste | 1,279 | 86.24 | 11.42 | -10.80 | 21.20 |

#### Q26 Average review score by delay bucket

`sql/06_seller_delivery_analysis.sql`: 3 rows in 1.87 s. First 3 rows:

| delay_bucket | delivered_orders | reviewed_orders | avg_review_score | low_score_pct | top_score_pct |
| --- | --- | --- | --- | --- | --- |
| On time or early | 89,936 | 89,443 | 4.291 | 9.23 | 62.21 |
| 1-3 days late | 1,870 | 1,852 | 3.291 | 32.18 | 33.15 |
| 4+ days late | 4,664 | 4,529 | 1.855 | 74.70 | 9.74 |

#### Q27 Sellers with the worst late-delivery rates

`sql/06_seller_delivery_analysis.sql`: 15 rows in 4.48 s. First 5 rows:

| worst_late_rank | seller_id | seller_state | delivered_orders | late_orders | late_rate_pct | avg_delay_days | avg_review_score | product_sales |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | ede0c03645598cdfc63ca8237acbe73d | SP | 43 | 14 | 32.56 | -4.12 | 3.57 | 2,431.95 |
| 2 | ad781527c93d00d89a11eecd9dcad7c1 | SP | 38 | 12 | 31.58 | -9.08 | 3.34 | 6,759.58 |
| 3 | 54965bbe3e4f07ae045b90b0b8541f52 | PR | 73 | 22 | 30.14 | -3.58 | 3.14 | 10,961.30 |
| 4 | 2a1348e9addc1af5aaa619b1a3679d6b | MG | 48 | 13 | 27.08 | 0.98 | 3.17 | 2,793.10 |
| 5 | 835f0f7810c76831d6c7d24c7a646d4d | SP | 42 | 11 | 26.19 | -5.90 | 3.36 | 5,060.10 |

#### Q28 Categories with the highest late-delivery rate

`sql/06_seller_delivery_analysis.sql`: 52 rows in 4.02 s. First 5 rows:

| worst_late_rank | product_category | delivered_orders | late_orders | late_rate_pct | avg_delay_days | avg_review_score |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | audio | 348 | 41 | 11.78 | -10.04 | 3.84 |
| 2 | home_confort | 392 | 37 | 9.44 | -9.76 | 3.89 |
| 3 | fashion_underwear_beach | 117 | 11 | 9.40 | -10.50 | 4.01 |
| 4 | books_technical | 256 | 21 | 8.20 | -11.33 | 4.43 |
| 5 | office_furniture | 1,254 | 101 | 8.05 | -11.82 | 3.64 |
<!-- query-results:end -->

## 3. Export plan: `data/dashboard_exports/`

Written by `src/03_export_csv.py`, one view to one file. The full data dictionary is in [tableau_handoff.md](tableau_handoff.md). Dates are ISO `YYYY-MM-DD`, flags are 0/1 with a readable label column, NULL becomes an empty cell, and column names are snake_case. `month` is always the first day of the month as a real date.

| File | Grain | Source view | Dashboard | Columns |
| --- | --- | --- | --- | --- |
| `exec_monthly_sales.csv` | month (26) | `vw_monthly_sales` | 1 Executive | `month`, `year_month_key`, `is_partial_month`, `month_status_label`, `orders`, `product_sales`, `freight_value`, `aov`, `unique_customers`, `items_sold` |
| `order_status_summary.csv` | month × status | `vw_monthly_order_status` | 1 Executive | `month`, `is_partial_month`, `month_status_label`, `order_status`, `orders`, `counted_orders` |
| `sales_by_state.csv` | customer state × month | `vw_state_monthly_sales` | 1 Executive | `customer_state`, `state_name`, `region`, `month`, `is_partial_month`, `month_status_label`, `orders`, `product_sales`, `freight_value` |
| `category_monthly.csv` | category × month | `vw_category_monthly` | 2 Product | `product_category`, `month`, `is_partial_month`, `month_status_label`, `product_sales`, `freight_value`, `items_sold`, `orders` |
| `top_products.csv` | product (32,729) | `vw_product_summary` | 2 Product | `product_id`, `product_category`, `sales_rank`, `product_sales`, `items_sold`, `orders`, `avg_price`, `freight_value` |
| `customer_summary.csv` | `customer_unique_id` (94,983) | `vw_customer_summary` | 3 Customer | `customer_unique_id`, `customer_state`, `state_name`, `region`, `first_order_date`, `last_order_date`, `cohort_month`, `orders`, `product_sales`, `freight_value`, `avg_order_value`, `recency_days`, `segment`, `spend_quintile`, `is_high_value`, `high_value_label`, `is_repeat_customer`, `repeat_label` |
| `customer_cohorts.csv` | cohort month × months since first order | `vw_customer_cohorts` | 3 Customer | `cohort_month`, `is_partial_cohort`, `cohort_status_label`, `months_since_first_order`, `cohort_size`, `active_customers`, `retention_rate` |
| `seller_summary.csv` | seller (3,053) | `vw_seller_summary` | 4 Seller and delivery | `seller_id`, `seller_state`, `state_name`, `region`, `product_sales`, `items_sold`, `orders`, `delivered_orders`, `late_orders`, `late_rate`, `on_time_rate`, `avg_delay_days`, `reviewed_orders`, `avg_review_score`, `sales_rank`, `meets_min_orders`, `min_orders_label` |
| `order_delivery_review.csv` | delivered order with a delivery date (96,470) | `vw_delivered_orders` | 4 Seller and delivery | `order_id`, `purchase_date`, `month`, `is_partial_month`, `month_status_label`, `customer_state`, `state_name`, `region`, `delivered_date`, `estimated_delivery_date`, `delivery_days`, `delay_days`, `delay_bucket`, `is_on_time`, `on_time_label`, `review_count`, `avg_review_score`, `product_sales`, `freight_value`, `item_count`, `seller_count` |

Notes for Tableau:
- **Do not join exports to each other inside Tableau.** Each one is already aggregated at its own grain (architecture section 5.2).
- `orders` in `category_monthly.csv` and `seller_summary.csv` **cannot be summed** across categories or sellers, because an order with two categories is counted in both (decision 3). Their `product_sales` **can** be summed, and it adds up to the exact total.
- `top_products.csv` holds **all** products with sales, plus a rank. Tableau shows the top N through a filter or parameter, so the dashboard is not limited to a fixed 20.

## 4. Partial-month rule (approved at Checkpoint A)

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

## 5. Customer segment rules (approved unchanged at Checkpoint A)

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

## 6. Other choices (approved at Checkpoint A)

| # | Choice | Proposal | Why |
| --- | --- | --- | --- |
| a | State of a customer who ordered from 2 states (37 people) | state of their **first** counted order | Matches the cohort logic (first order) and keeps one row per person |
| b | Minimum size for seller rankings (Q22, Q27, `meets_min_orders`) | **30 delivered orders** (627 sellers qualify) | Late rate and review need delivered orders, so the minimum is counted on the same base |
| c | Minimum size for category late-rate ranking (Q28) | **100 delivered orders** | Categories are bigger than sellers; this removes tiny categories with noisy rates |
| d | `top_products.csv` content | all 32,729 sold products with `sales_rank` | Tableau filters to the top N; the export stays reusable |

## 7. Change log (Phase 3)

Every change made after the plan was approved, with the reason for it.

| When | Change | Why |
| --- | --- | --- |
| Step 2 | Export column `year_month` renamed to `year_month_key` | `YEAR_MONTH` is a reserved word in MySQL (an `INTERVAL` unit), and `dim_date` already uses `year_month_key`. Keeping one name avoids quoting it everywhere. |
| Step 2 | `avg_review_score` in `vw_order` is filled only for delivery-eligible orders, like the delivery metrics | The delivered-only rule for reviews (architecture 8.1) then lives in the view itself. Any `AVG()` over any view skips non-delivered orders automatically, so a query cannot apply the rule wrongly. `review_count` stays filled for every order, because it is a plain fact. |
| Step 2 | `vw_brazil_state` added (27 states with readable names and regions) | The export plan promised readable state names. A view keeps the labels in the database, so the export script stays a plain `SELECT`. |
| Step 3 | Q04, Q16 and Q24 aliases renamed (`bucket`, `state`, `purchase_month`) | MySQL can resolve a `GROUP BY` name to a select-list alias. An alias with the same name as the grouped column, used together with `GROUPING()`, is ambiguous, and distinct names remove that risk. |
| Step 3 | Q24 total row shows an empty `is_partial_month` | A `MAX()` over all months put 1 on the `ALL` row, which wrongly suggested the total was a partial month. A total row has no month, so the flag is left empty. |
| Step 3 | Q01 `expected_from` label for `etl_quality_log` changed from "built by loader" to `etl_quality_log.csv` | The old label was wrong. That table is loaded from the cleaning log CSV, not built by the loader. |
| Checkpoint B | `docs/dataset.md` reconciliation corrected: 389 → 303 mismatched orders, 99.61% → 99.69% match rate. Q04 header comment updated to match | The profiling notebook compared money as floats, so 86 orders that differ by exactly 1 cent were counted as mismatches. Exact `DECIMAL` arithmetic in Q04 gives 303. The total gap of 165,318.88 BRL is unchanged. Full note in dataset.md. |
| Checkpoint B | Repeat-customer definition kept at 2+ counted orders | Owner's decision. One definition everywhere, matching architecture 8.2. The 823 same-day repeaters (28.5% of repeaters) are documented as a caveat in `reports/findings_draft.md`. |
| Step 4 | No schema change. The 6 analysis indexes were dropped for the demonstration and re-created exactly | Results in [index_performance.md](index_performance.md). The index list after the test is identical to the snapshot taken before it (22 indexes). |
| Step 5 | Readable label columns added to exports: `month_status_label` (also in `order_status_summary`, `sales_by_state`, `category_monthly` and `order_delivery_review`), `cohort_status_label` and `min_orders_label` | The Step 5 requirement: flags as 0/1 **plus** a readable label where helpful. The labels are computed from the view's own flag in the export `SELECT`, so no rule is re-implemented. |
| Step 6 | `pytest==9.2.0` added to `requirements.txt`, installed in `.venv` only | Needed for `tests/test_exports.py` |
| Checkpoint C | The 7 small exports are committed. `customer_summary.csv` (14.6 MB) and `order_delivery_review.csv` (16.9 MB) are added to `.gitignore`, together with the export script's `*.csv.tmp` files | Owner's decision. The project limit is 5 MB per file. The small files let a reader see real output without running MySQL, and the large ones are rebuilt deterministically by `src/03_export_csv.py`. Attribution (CC BY-NC-SA 4.0, Olist) is in `data/dashboard_exports/README.md`, as architecture section 14 requires. |
