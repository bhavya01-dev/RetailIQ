# Tableau hand-off: data dictionary for the dashboard exports

The 9 CSV files in `data/dashboard_exports/` are written by `python src/03_export_csv.py` from the reporting views in [sql/07_reporting_views.sql](../sql/07_reporting_views.sql), and checked by `python -m pytest tests/`.

## Rules that apply to every file

- **Currency is BRL.** Put "BRL" on every money axis and KPI.
- **Product sales exclude freight.** "Sales" here is never profit, because the data has no costs.
- **Sales metrics count only counted orders:** not canceled or unavailable, and the order has items. Delivery and review metrics use only delivered orders that have a delivery date. The status summary uses all orders. Full definitions: [architecture.md](architecture.md) section 8 and [sql_catalog.md](sql_catalog.md) section 0.
- **Format:** UTF-8 and comma-separated, with a header row. Dates are `YYYY-MM-DD`. `month` and `cohort_month` are always the first day of the month, so Tableau reads them as real dates. Flags are `0`/`1`, with a readable `_label` column next to them. An empty cell means "no value" (NULL), never zero.
- **Partial months:** `is_partial_month = 1` for 2016-09 to 2016-12, 2018-09 and 2018-10. Filter them out or annotate them on trend charts. The complete months are 2017-01 to 2018-08.
- **Do not join these files to each other in Tableau.** Each one is already summed at its own grain. Joining them would repeat rows and inflate totals (architecture section 5.2). Use one file per sheet, or blend on `month` only when you need to.
- **Some columns cannot be summed.** These are marked **non-additive** below. They are rates, averages, distinct counts, or order counts that overlap across categories and sellers. Use their sums only within the grain shown, or rebuild them in Tableau from the additive columns. For example, AOV = `SUM(product_sales) / SUM(orders)`.

Types: **Date**, **Text**, **Whole number**, **Decimal** (exact, 2 to 4 decimal places), **Flag** (whole number 0/1).

---

## 1. `exec_monthly_sales.csv`: Dashboard 1, Executive Sales Overview

**Grain:** one row per calendar month, 2016-09 to 2018-10 (26 rows). Months with no counted orders (2016-11 and 2018-10) are included with 0 sales. **Source:** `vw_monthly_sales`.

| Column | Type | Meaning |
| --- | --- | --- |
| `month` | Date | First day of the purchase month (key) |
| `year_month_key` | Text | Same month as text, e.g. `2017-11` |
| `is_partial_month` | Flag | 1 = outside the complete window 2017-01 to 2018-08 |
| `month_status_label` | Text | `Partial month` / `Complete month` |
| `orders` | Whole number | Counted orders placed in the month |
| `product_sales` | Decimal | Sum of item prices, BRL |
| `freight_value` | Decimal | Sum of freight, BRL |
| `aov` | Decimal | Product sales ÷ orders, BRL. Empty when orders = 0. **Non-additive.** |
| `unique_customers` | Whole number | Distinct people buying in the month. **Non-additive across months**, because a repeat buyer appears in several months. Use `customer_summary.csv` for the overall total. |
| `items_sold` | Whole number | Item lines sold (one line = one unit) |

## 2. `order_status_summary.csv`: Dashboard 1

**Grain:** one row per month and order status that exists (136 rows). **All 99,441 orders**, every status. **Source:** `vw_monthly_order_status`.

| Column | Type | Meaning |
| --- | --- | --- |
| `month` | Date | Purchase month (key, with `order_status`) |
| `is_partial_month` | Flag | As above |
| `month_status_label` | Text | As above |
| `order_status` | Text | `delivered`, `shipped`, `canceled`, `unavailable`, `invoiced`, `processing`, `created`, `approved` (key) |
| `orders` | Whole number | All orders with this status in the month |
| `counted_orders` | Whole number | Those of them that count in sales metrics. Always 0 for `canceled` and `unavailable`. |

## 3. `sales_by_state.csv`: Dashboard 1

**Grain:** one row per customer state and month that has counted sales (558 rows). **Source:** `vw_state_monthly_sales`.

| Column | Type | Meaning |
| --- | --- | --- |
| `customer_state` | Text | 2-letter state code of the delivery address, e.g. `SP` (key, with `month`) |
| `state_name` | Text | Readable name, e.g. `São Paulo`. Use this as a Tableau geographic role: State/Province, country Brazil. |
| `region` | Text | Official region: `Norte`, `Nordeste`, `Centro-Oeste`, `Sudeste`, `Sul` |
| `month` | Date | Purchase month |
| `is_partial_month` | Flag | As above |
| `month_status_label` | Text | As above |
| `orders` | Whole number | Counted orders |
| `product_sales` | Decimal | BRL |
| `freight_value` | Decimal | BRL |

## 4. `category_monthly.csv`: Dashboard 2, Product and Category Performance

**Grain:** one row per product category and month that has counted sales (1,282 rows). **Source:** `vw_category_monthly`.

| Column | Type | Meaning |
| --- | --- | --- |
| `product_category` | Text | English category name, `unknown` for uncategorised products (key, with `month`) |
| `month` | Date | Purchase month |
| `is_partial_month` | Flag | As above |
| `month_status_label` | Text | As above |
| `product_sales` | Decimal | Sales of items in this category, BRL. Additive across categories. |
| `freight_value` | Decimal | Freight on those items, BRL. Freight-to-price ratio = `SUM(freight_value) / SUM(product_sales)`. |
| `items_sold` | Whole number | Item lines sold |
| `orders` | Whole number | Orders containing the category. **Non-additive across categories**, because an order with 2 categories counts in both. |

## 5. `top_products.csv`: Dashboard 2

**Grain:** one row per product with counted sales (32,729 rows). The file holds every sold product, not only the top 20: use a Top N filter or parameter on `sales_rank`. **Source:** `vw_product_summary`.

| Column | Type | Meaning |
| --- | --- | --- |
| `product_id` | Text | Anonymised Olist product ID (key) |
| `product_category` | Text | English category name |
| `sales_rank` | Whole number | 1 = highest product sales. Ties share a rank. |
| `product_sales` | Decimal | BRL |
| `items_sold` | Whole number | Units sold |
| `orders` | Whole number | Orders containing the product |
| `avg_price` | Decimal | Product sales ÷ items sold, BRL. **Non-additive.** |
| `freight_value` | Decimal | Freight on this product's items, BRL |

## 6. `customer_summary.csv`: Dashboard 3, Customer Intelligence

**Grain:** one row per real person, `customer_unique_id` (94,983 rows, the unique-customer KPI). Only counted orders. RFM snapshot date: **2018-09-04**. **Source:** `vw_customer_summary`.

| Column | Type | Meaning |
| --- | --- | --- |
| `customer_unique_id` | Text | The real person (key) |
| `customer_state` | Text | State of the person's **first** counted order |
| `state_name`, `region` | Text | As above |
| `first_order_date` | Date | First counted order |
| `last_order_date` | Date | Most recent counted order |
| `cohort_month` | Date | Month of the first order (links to `customer_cohorts.csv`) |
| `orders` | Whole number | Counted orders (RFM **frequency**) |
| `product_sales` | Decimal | Total spend, BRL (RFM **monetary**) |
| `freight_value` | Decimal | Total freight paid, BRL |
| `avg_order_value` | Decimal | Spend ÷ orders. **Non-additive.** |
| `recency_days` | Whole number | Days from the last order to 2018-09-04 (RFM **recency**). **Non-additive.** |
| `segment` | Text | `Champions` (2+ orders, ≤ 180 days), `Loyal` (2+ orders, > 180 days), `New` (1 order, ≤ 90 days), `Cooling` (1 order, 91 to 365 days), `Lapsed` (1 order, > 365 days) |
| `spend_quintile` | Whole number | 1 = top 20% by spend … 5 = bottom 20% |
| `is_high_value` | Flag | 1 = spend ≥ 179.90 BRL, the top-20% cut-off with ties included (20.21% of customers) |
| `high_value_label` | Text | `High value` / `Standard` |
| `is_repeat_customer` | Flag | 1 = 2 or more counted orders. Repeat rate = `AVG(is_repeat_customer)` = 3.04%. |
| `repeat_label` | Text | `Repeat customer` / `One-time customer` |

## 7. `customer_cohorts.csv`: Dashboard 3

**Grain:** one row per cohort month and months since the first order that has active customers (220 rows). An offset with nobody active has no row, so treat it as 0%, unless that month lies after 2018-08, where it has not been observed yet. **Source:** `vw_customer_cohorts`.

| Column | Type | Meaning |
| --- | --- | --- |
| `cohort_month` | Date | Month of the first counted order (key, with the offset) |
| `is_partial_cohort` | Flag | 1 = the cohort month is a partial month |
| `cohort_status_label` | Text | `Partial month` / `Complete month` |
| `months_since_first_order` | Whole number | 0 = the first month, 1 = the next month, and so on |
| `cohort_size` | Whole number | People in the cohort (the same on every row of a cohort) |
| `active_customers` | Whole number | Cohort members with a counted order in that month |
| `retention_rate` | Decimal | `active_customers ÷ cohort_size` (0 to 1, 4 decimals). **Non-additive.** |

## 8. `seller_summary.csv`: Dashboard 4, Seller, Delivery and Satisfaction

**Grain:** one row per seller with counted sales (3,053 rows). Sales come from the seller's own items. Delivery and review figures use the seller's delivered orders. An order with 2 sellers counts for both. **Source:** `vw_seller_summary`.

| Column | Type | Meaning |
| --- | --- | --- |
| `seller_id` | Text | Anonymised seller ID (key) |
| `seller_state` | Text | Seller's state code |
| `state_name`, `region` | Text | As above |
| `product_sales` | Decimal | BRL. Additive: sums to the total. |
| `items_sold` | Whole number | Item lines sold |
| `orders` | Whole number | Counted orders containing the seller's items. **Non-additive across sellers.** |
| `delivered_orders` | Whole number | Of those, delivered with a delivery date |
| `late_orders` | Whole number | Delivered after the estimated date |
| `late_rate` | Decimal | `late_orders ÷ delivered_orders` (0 to 1). Empty if no delivered orders. **Non-additive.** |
| `on_time_rate` | Decimal | `1 − late_rate`. Empty if no delivered orders. **Non-additive.** |
| `avg_delay_days` | Decimal | Average delay in calendar days. Negative = early. Empty if no delivered orders. |
| `reviewed_orders` | Whole number | Delivered orders that have a review |
| `avg_review_score` | Decimal | Average of per-order review scores (1 to 5). Empty if no reviews. **Non-additive.** |
| `sales_rank` | Whole number | 1 = highest sales among all sellers |
| `meets_min_orders` | Flag | 1 = 30 or more delivered orders. **Filter on this before ranking by late rate or review**, so tiny sellers do not distort the ranking. |
| `min_orders_label` | Text | `30+ delivered orders` / `Under 30 delivered orders` |

## 9. `order_delivery_review.csv`: Dashboard 4

**Grain:** one row per delivered order that has a delivery date (96,470 rows). **Source:** `vw_delivered_orders`.

| Column | Type | Meaning |
| --- | --- | --- |
| `order_id` | Text | Key |
| `purchase_date` | Date | Day the order was placed |
| `month` | Date | Purchase month |
| `is_partial_month`, `month_status_label` | Flag, Text | As above |
| `customer_state`, `state_name`, `region` | Text | Delivery destination |
| `delivered_date` | Date | Day the customer received it |
| `estimated_delivery_date` | Date | Date promised at purchase |
| `delivery_days` | Whole number | Calendar days from purchase to delivery |
| `delay_days` | Whole number | Delivered date minus estimated date, in calendar days. Positive = late, 0 or negative = on time. |
| `delay_bucket` | Text | `On time or early`, `1-3 days late`, `4+ days late` |
| `is_on_time` | Flag | 1 = `delay_days` ≤ 0. On-time rate = `AVG(is_on_time)`. |
| `on_time_label` | Text | `On time` / `Late` |
| `review_count` | Whole number | Reviews on this order (0 to 3) |
| `avg_review_score` | Decimal | Average review score of this order (1 to 5). Each order counts once. Empty if no review (646 orders). |
| `product_sales`, `freight_value` | Decimal | The order's item value and freight, BRL |
| `item_count` | Whole number | Item lines in the order |
| `seller_count` | Whole number | Distinct sellers in the order |

**Suggested Tableau skill demo:** the review score by delay bucket uses this file directly. A `FIXED` LOD expression, such as `{FIXED [customer_state] : AVG([is_on_time])}`, gives the on-time rate by state for a map while other filters stay active.

## Licence and attribution

The exports are derived from the [Brazilian E-Commerce Public Dataset by Olist](https://www.kaggle.com/datasets/olistbr/brazilian-ecommerce), licensed CC BY-NC-SA 4.0. Any published dashboard or shared file must credit Olist and stay non-commercial, and adapted data must be shared under the same licence.
