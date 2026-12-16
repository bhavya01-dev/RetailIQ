# Dataset notes: grain, findings and cleaning rules

All numbers come from [notebooks/01_data_profiling.ipynb](../notebooks/01_data_profiling.ipynb), run on the raw Olist files. Currency is BRL throughout.

## 1. Grain of each table

The grain is what one row represents. Most wrong numbers in analytics come from mixing grains, for example summing payments after joining them to items.

| File | Rows | One row per | Primary key (verified unique) |
| --- | ---: | --- | --- |
| orders | 99,441 | Order | `order_id` |
| order_items | 112,650 | Product line within an order | `order_id` + `order_item_id` |
| order_payments | 103,886 | Payment record within an order | `order_id` + `payment_sequential` |
| order_reviews | 99,224 | Review of an order | `review_id` + `order_id` (**`review_id` alone is not unique**) |
| customers | 99,441 | `customer_id` (one per order) | `customer_id` |
| products | 32,951 | Product | `product_id` |
| sellers | 3,095 | Seller | `seller_id` |
| category translation | 71 | Portuguese category name | `product_category_name` |
| geolocation | 1,000,163 | *No real grain*: many rows per zip prefix | none (not used in the MVP) |

Relationships: an order has 0 to 21 items, 0 to 29 payment rows and 0 to 3 reviews. So joining items, payments and reviews together multiplies rows. Always aggregate each one to order level first.

## 2. Key findings

### Size and dates
- **99,441 orders**, purchased from **2016-09-04 to 2018-10-17**.
- Partial or sparse months: 2016-09 (4 orders), 2016-10 (324), 2016-12 (1), 2018-09 (16), 2018-10 (4). **2016-11 has no orders at all.** The median month has 4,285 orders.
- The usable trend window is **2017-01 to 2018-08**: 20 complete months. 2017-01 is low (800 orders, first order on the 5th) because the business was still ramping up, but the month has orders throughout.

### Order status and delivery dates
| Status | Orders | Share |
| --- | ---: | ---: |
| delivered | 96,478 | 97.02% |
| shipped | 1,107 | 1.11% |
| canceled | 625 | 0.63% |
| unavailable | 609 | 0.61% |
| invoiced | 314 | 0.32% |
| processing | 301 | 0.30% |
| created | 5 | 0.01% |
| approved | 2 | 0.00% |

- **8 delivered orders have no customer delivery date.** 14 delivered orders have no approval date and 2 have no carrier date.
- **6 canceled orders do have a customer delivery date.**
- The other 2,957 missing delivery dates belong to orders that were never delivered, which is expected.
- **Delivery metric base:** 96,470 delivered orders with a delivery date.

### Date inconsistencies (1,382 orders, 1.39%)
| Rule broken | Orders |
| --- | ---: |
| Carrier pickup before payment approval | 1,359 |
| Carrier pickup before purchase | 166 |
| Customer delivery before carrier pickup | 23 |
| Approval before purchase / delivery before purchase / estimate before purchase | 0 |

- Most "pickup before approval" cases are less than a day apart (median −0.72 days). That looks like a timestamp-recording quirk, not a real error. The worst case is −171 days.
- **No order is delivered before it was purchased.** So the inconsistencies do not affect *delivery time* (delivery − purchase) or *delivery delay* (delivery − estimate).

### Customers
- `customer_id` is unique per order: 99,441 orders map to 99,441 IDs.
- There are 96,096 real people (`customer_unique_id`).
- **Repeat customers: 2,997 = 3.12%** across all statuses, or **3.04%** counting only sales-eligible orders. The maximum is 17 orders for one person.

### Reviews
- **`review_id` is not unique.** 789 review IDs appear on 1,603 rows, each time attached to a different order. The pair (`review_id`, `order_id`) is unique.
- 547 orders have more than one review, and in 202 of them the scores differ. 768 orders have no review.
- Comment title is 88% empty and the comment message is 59% empty. Both are free text and out of scope.

### Payments
- 2,961 orders have more than one payment row (split payments, vouchers).
- 9 rows have `payment_value = 0`: 3 are `not_defined` (all on canceled orders) and 6 are `voucher`. 2 rows have 0 installments. No values are negative.
- 1 order has items but no payment record.

### Items and products
- No price is 0 or negative (minimum 0.85). **383 items have freight of 0**, which plausibly means free shipping.
- **610 products have no category.** These are the same 610 that lack name length, description length and photo count. They carry 1,603 items worth 179,535.28 BRL, which is 1.32% of product sales.
- **2 categories have no English translation:** `portateis_cozinha_e_preparadores_de_alimentos` (10 products) and `pc_gamer` (3 products). Together they carry 24 items worth 5,514.48 BRL.
- Column name typos: `product_name_lenght` and `product_description_lenght`.
- 2 products have no size or weight, and 4 have weight 0.

### Orphan keys and missing children
- **No orphan keys.** Every item points to an existing order, product and seller, and every order to an existing customer. Payments and reviews all point to existing orders.
- **775 orders have no items:** 603 unavailable, 164 canceled, 5 created, 2 invoiced, 1 shipped.

### Item vs payment reconciliation
Product sales (item price) total **13,591,643.70 BRL**, freight **2,251,909.54**, price + freight **15,843,553.24**, and payments **16,008,872.12**. Payments are **165,318.88 BRL higher**. The gap breaks down fully:

| Source of gap | BRL |
| --- | ---: |
| Payments on the 775 orders with no items (mostly unavailable and canceled) | 162,591.95 |
| Item value on the 1 order with no payment | −143.46 |
| 303 orders where payment ≠ price + freight by more than 1 cent | 2,871.06 |
| Rounding: 273 orders that differ by exactly 1 cent | −0.67 |
| **Total** | **165,318.88** |

Of the 98,665 orders that have both items and payments, **99.69% (98,362) match within 1 cent**: 98,089 match exactly and 273 differ by exactly 1 cent. The dataset does not explain the 303 mismatches. Installment interest or vouchers are plausible causes, but we cannot prove it.

> **Correction (Phase 3, Checkpoint B).** This section first said **389** mismatched orders (2,870.86 BRL), rounding of −0.47 BRL and a 99.61% match rate. Those figures came from the profiling notebook, which held money as floating-point numbers. A float cannot store most cents exactly: 10.11 − 10.10 comes out as 0.0099999… or 0.0100000…02. So 86 orders that differ by **exactly** 1 cent landed just above the 1-cent tolerance and were counted as mismatches. MySQL stores money as exact `DECIMAL`, and query Q04 (`sql/02_data_quality.sql`) recounted the orders: 303 mismatches and 273 one-cent differences. The **total gap of 165,318.88 BRL is unchanged**, because the 86 orders only moved between two rows of the table above. The notebook's printed output still shows the old float-based figures. It is kept as the original profiling record, and this note supersedes it. Lesson: compare money as exact decimals, never as floats.

### Geolocation (profiled only)
It has 1,000,163 rows, of which 261,831 are exact duplicates, covering 19,015 zip prefixes. Some coordinates fall outside Brazil. It is not used in the MVP.

### Earlier assumptions checked
| Assumption | Verdict |
| --- | --- |
| ~100k orders | Confirmed: 99,441 |
| 2016–2018 range | Confirmed: 2016-09-04 to 2018-10-17. Only Jan 2017 to Aug 2018 is complete. |
| Repeat customers about 3% | Confirmed: 3.12% (3.04% sales-eligible) |
| Zip codes can have leading zeros | Confirmed: 23,995 customer and 1,027 seller zips start with `0`. pandas drops the zero unless the column is read as text (`09790` becomes `9790`). |

## 3. Cleaning rules (approved at Checkpoint 1)

Guiding principle: **flag, don't delete.** No exact duplicate rows exist in any file we use, so **this plan drops 0 rows**, and total product sales stay at 13,591,643.70 BRL before and after cleaning.

| # | File | Rule | Reason | Rows affected |
| --- | --- | --- | --- | ---: |
| 1 | all used files | Drop exact duplicate rows (counted in log) | True duplicates double-count | 0 |
| 2 | orders, items, reviews | Parse all date columns to datetime | Enables date maths; 0 values failed to parse | 8 columns |
| 3 | customers, sellers | Keep zip prefixes as 5-character text | Preserves leading zeros | 23,995 + 1,027 start with 0 |
| 4 | orders | Keep missing delivery dates on non-delivered orders | Legitimate: never delivered | 2,957 (no change) |
| 5 | orders | Flag `is_delivered_without_date` | Delivered but no date; excluded from delivery metrics by the existing rule | 8 |
| 6 | orders | Flag `is_canceled_with_delivery_date` | Status and dates disagree | 6 |
| 7 | orders | Flag `is_date_inconsistent` (any of the 3 broken rules above) | Transparency; does not affect delivery time or delay | 1,382 |
| 8 | orders | Flag `has_no_items` | No product sales; kept for the order status chart | 775 |
| 9 | orders | Flag `has_no_payment` | Reconciliation transparency | 1 |
| 10 | payments | Flag `is_zero_value` | Zero-value voucher and `not_defined` rows | 9 |
| 11 | payments | Flag `is_zero_installments` | Installments should be ≥ 1 | 2 |
| 12 | reviews | Drop columns `review_comment_title`, `review_comment_message` | Free text is out of scope | 99,224 rows, 2 columns |
| 13 | reviews | Keep all rows; flag `is_shared_review_id`; key = (`review_id`, `order_id`) | `review_id` is reused across orders; surrogate key added in the MySQL phase | 1,603 |
| 14 | products | Rename `product_name_lenght` → `product_name_length`, `product_description_lenght` → `product_description_length` | Fix source typos | 2 columns |
| 15 | products | Missing category becomes `unknown` | Keeps these products in category analysis | 610 |
| 16 | products | Add `product_category_name_english` from the translation file. Fallback: manual names for the 2 untranslated categories (`portable_kitchen_and_food_preparers`, `pc_gamer`); `unknown` maps to `unknown`; any future unmatched category keeps its Portuguese name and is logged | Every product gets an English label | 13 via fallback |
| 17 | products | Leave missing or zero size/weight as they are (no imputation) | Not used in MVP metrics; guessing would invent data | 2 missing, 4 zero |
| 18 | items | Keep freight = 0 as is, no flag | Plausibly free shipping, not an error | 383 |
| 19 | customers | Keep both `customer_id` and `customer_unique_id` | Order-level vs person-level | 0 |
| 20 | sellers | Leave city text as is | Only state is used for maps; 24 messy city names noted | 0 |
| 21 | geolocation | Not cleaned, not written | Out of MVP scope | n/a |

### Decisions made at Checkpoint 1
1. **Rule 16 approved:** `portateis_cozinha_e_preparadores_de_alimentos` becomes `portable_kitchen_and_food_preparers`, and `pc_gamer` stays `pc_gamer`. Any other unmatched category keeps its Portuguese name and is logged.
2. **Rule 7 approved:** date-inconsistent orders are flagged and stay in all metrics.
3. **Test reworded:** every delivered order has a delivery date or is flagged `is_delivered_without_date` (updated in architecture.md section 11).
4. **Metric rule changed:** orders with no items (`has_no_items`) are **not** counted in sales metrics, including the order count and AOV. After excluding canceled and unavailable orders, this removes 8 more orders (5 created, 2 invoiced, 1 shipped). They still appear in the order status chart. Updated in architecture.md section 8.1.
