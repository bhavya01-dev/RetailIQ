# MySQL schema design

**Status: approved at Checkpoint A, implemented in [sql/01_schema.sql](../sql/01_schema.sql), loaded and validated at Checkpoint B.** The schema was built exactly as designed; implementation notes are in section 6.

- Database `retailiq`, engine InnoDB, character set `utf8mb4`, collation `utf8mb4_0900_ai_ci` (the MySQL 8+/9 default).
- Target server: MySQL Community Server 9.6 (already installed and running on the development Mac).
- Source: the cleaned CSVs in `data/processed/` (see [dataset.md](dataset.md) for how they were cleaned).
- Every type and constraint below was checked against the cleaned data first (section 5), so the load should not fail.

## 1. Entity-relationship diagram

```mermaid
erDiagram
    dim_customer ||--|| fact_order : "places"
    dim_date ||--o{ fact_order : "purchase date"
    fact_order ||--o{ fact_order_item : "contains"
    fact_order ||--o{ fact_payment : "paid by"
    fact_order ||--o{ fact_review : "reviewed in"
    dim_product ||--|{ fact_order_item : "sold as"
    dim_seller ||--|{ fact_order_item : "sold by"

    fact_order {
        char32 order_id PK
        char32 customer_id FK
        varchar order_status
        datetime order_purchase_timestamp
        date order_purchase_date FK "generated"
        datetime order_approved_at
        datetime order_delivered_carrier_date
        datetime order_delivered_customer_date
        date order_estimated_delivery_date
        tinyint is_delivered_without_date
        tinyint is_canceled_with_delivery_date
        tinyint is_date_inconsistent
        tinyint has_no_items
        tinyint has_no_payment
    }
    fact_order_item {
        char32 order_id PK, FK
        smallint order_item_id PK
        char32 product_id FK
        char32 seller_id FK
        datetime shipping_limit_date
        decimal price
        decimal freight_value
    }
    fact_payment {
        char32 order_id PK, FK
        smallint payment_sequential PK
        varchar payment_type
        smallint payment_installments
        decimal payment_value
        tinyint is_zero_value
        tinyint is_zero_installments
    }
    fact_review {
        int review_key PK "surrogate"
        char32 review_id UK "with order_id"
        char32 order_id FK, UK
        tinyint review_score
        datetime review_creation_date
        datetime review_answer_timestamp
        tinyint is_shared_review_id
    }
    dim_customer {
        char32 customer_id PK
        char32 customer_unique_id
        varchar customer_zip_code_prefix
        varchar customer_city
        char2 customer_state
    }
    dim_product {
        char32 product_id PK
        varchar product_category_name
        varchar product_category_name_english
        smallint product_name_length
        smallint product_description_length
        smallint product_photos_qty
        int product_weight_g
        smallint product_length_cm
        smallint product_height_cm
        smallint product_width_cm
    }
    dim_seller {
        char32 seller_id PK
        varchar seller_zip_code_prefix
        varchar seller_city
        char2 seller_state
    }
    dim_date {
        date date_key PK
        smallint year
        tinyint quarter
        tinyint month
        varchar month_name
        char7 year_month_key
        tinyint day_of_month
        tinyint day_of_week
        varchar day_name
        tinyint is_weekend
    }
    etl_quality_log {
        int log_id PK
        varchar file_name UK "with step_name"
        varchar step_name UK
        int rows_before
        int rows_after
        int rows_dropped
        int rows_flagged
        varchar note
    }
```

How to read the relationship symbols:
- **Each `customer_id` has exactly one order** (`||--||`). This was verified in profiling. The real person is `customer_unique_id`.
- **An order can have zero or more items, payments and reviews** (`||--o{`). 775 orders have no items, 1 has no payment and 768 have no review.
- **Every product and every seller appears in at least one item** (`||--|{`).
- **`etl_quality_log` stands alone.** It describes the ETL run, not the business.

## 2. Tables

Load order (parents before children): `dim_date`, `dim_customer`, `dim_product`, `dim_seller` → `fact_order` → `fact_order_item`, `fact_payment`, `fact_review` → `etl_quality_log`.

Expected rows: `dim_date` 1,096 · `dim_customer` 99,441 · `dim_product` 32,951 · `dim_seller` 3,095 · `fact_order` 99,441 · `fact_order_item` 112,650 · `fact_payment` 103,886 · `fact_review` 99,224 · `etl_quality_log` 43.

Notes that apply to every table:
- **`CHAR(32)` for Olist IDs.** Every ID is exactly 32 hex characters (verified). A fixed-length type matches the data exactly.
- **Flags are `TINYINT(1) NOT NULL` with `CHECK (flag IN (0, 1))`.** The CSVs store them as `True`/`False`, and the loader converts them to 1/0. With 0/1 values, `SUM(flag)` counts the flagged rows directly.
- **Columns are only nullable where the cleaned data actually has nulls.** Everything else is `NOT NULL`, so a bad load fails loudly instead of quietly storing gaps.

### 2.1 `dim_date`
**Purpose:** a calendar table for grouping by year, quarter, month and weekday without date functions in every query.
**Grain:** one row per calendar day, **2016-01-01 to 2018-12-31** (1,096 days). The loader builds it in Python; it does not come from a CSV.
**PK:** `date_key`. **FKs:** none (it is a parent).

| Column | Type | Null | Reason |
| --- | --- | --- | --- |
| `date_key` | `DATE` | NO | A real date, so it joins directly to date columns and Tableau reads it as a date |
| `year` | `SMALLINT` | NO | |
| `quarter` | `TINYINT` | NO | 1–4 |
| `month` | `TINYINT` | NO | 1–12 |
| `month_name` | `VARCHAR(9)` | NO | "January" … "September" (9 characters is the longest) |
| `year_month_key` | `CHAR(7)` | NO | Text like `2017-01`. It sorts correctly and makes monthly grouping easy. Not called `year_month`, because that is a reserved word in MySQL. |
| `day_of_month` | `TINYINT` | NO | 1–31 |
| `day_of_week` | `TINYINT` | NO | 1 = Monday … 7 = Sunday (ISO standard) |
| `day_name` | `VARCHAR(9)` | NO | "Monday" … "Wednesday" |
| `is_weekend` | `TINYINT(1)` | NO | 1 for Saturday and Sunday |

### 2.2 `dim_customer`
**Purpose:** where each order was shipped, and which real person placed it.
**Grain:** one row per `customer_id`. Olist creates a new one for every order. **PK:** `customer_id`. **FKs:** none.

| Column | Type | Null | Reason |
| --- | --- | --- | --- |
| `customer_id` | `CHAR(32)` | NO | |
| `customer_unique_id` | `CHAR(32)` | NO | The real person (96,096 distinct). It is indexed because repeat-customer and RFM analysis group by it. |
| `customer_zip_code_prefix` | `VARCHAR(5)` | NO | Text, not a number, so leading zeros survive (`09790`). `CHECK` requires exactly 5 digits. |
| `customer_city` | `VARCHAR(50)` | NO | Longest value is 32 characters; leaves headroom |
| `customer_state` | `CHAR(2)` | NO | Brazilian state code, always 2 letters |

### 2.3 `dim_product`
**Purpose:** category and physical attributes of each product.
**Grain:** one row per product. **PK:** `product_id`. **FKs:** none.

| Column | Type | Null | Reason |
| --- | --- | --- | --- |
| `product_id` | `CHAR(32)` | NO | |
| `product_category_name` | `VARCHAR(60)` | NO | Portuguese name, or `unknown` for the 610 products that had none. Longest is 46 characters. |
| `product_category_name_english` | `VARCHAR(60)` | NO | English name, including the 2 manual translations. Longest is 39 characters. |
| `product_name_length` | `SMALLINT` | YES | Null for the 610 uncategorised products. This counts characters in the name; it is not the name itself. |
| `product_description_length` | `SMALLINT` | YES | Max 3,992 fits in SMALLINT (max 32,767) |
| `product_photos_qty` | `SMALLINT` | YES | Max 20 |
| `product_weight_g` | `INT` | YES | Max 40,425 g. INT rather than SMALLINT for safety; 4 products weigh 0 (kept, rule 17). |
| `product_length_cm` | `SMALLINT` | YES | 2 products have no measurements |
| `product_height_cm` | `SMALLINT` | YES | |
| `product_width_cm` | `SMALLINT` | YES | |

The translation CSV is not loaded as its own table, because cleaning already merged the English names into products. One table is simpler than a product → category join.

### 2.4 `dim_seller`
**Purpose:** seller location. **Grain:** one row per seller. **PK:** `seller_id`. **FKs:** none.

| Column | Type | Null | Reason |
| --- | --- | --- | --- |
| `seller_id` | `CHAR(32)` | NO | |
| `seller_zip_code_prefix` | `VARCHAR(5)` | NO | Same rule as customers: text, 5 digits |
| `seller_city` | `VARCHAR(50)` | NO | Longest value is 40 characters. 24 messy values are kept as-is (rule 20). |
| `seller_state` | `CHAR(2)` | NO | |

### 2.5 `fact_order`
**Purpose:** one record per order: status, timeline and data-quality flags.
**Grain:** one row per order. **PK:** `order_id`.
**FKs:** `customer_id` → `dim_customer`, `order_purchase_date` → `dim_date`.

| Column | Type | Null | Reason |
| --- | --- | --- | --- |
| `order_id` | `CHAR(32)` | NO | |
| `customer_id` | `CHAR(32)` | NO | |
| `order_status` | `VARCHAR(20)` | NO | `CHECK` limits it to the 8 statuses in the data (see decision 5) |
| `order_purchase_timestamp` | `DATETIME` | NO | The main date for all sales metrics |
| `order_purchase_date` | `DATE` | NO | **Stored generated column** = `CAST(order_purchase_timestamp AS DATE)`. MySQL computes it, the loader never writes it, and it is the FK to `dim_date`. |
| `order_approved_at` | `DATETIME` | YES | 160 nulls |
| `order_delivered_carrier_date` | `DATETIME` | YES | 1,783 nulls |
| `order_delivered_customer_date` | `DATETIME` | YES | 2,965 nulls: 2,957 never delivered, plus 8 flagged |
| `order_estimated_delivery_date` | `DATE` | NO | Always midnight in the data (verified), so DATE loses nothing |
| `is_delivered_without_date` | `TINYINT(1)` | NO | 8 rows = 1 |
| `is_canceled_with_delivery_date` | `TINYINT(1)` | NO | 6 |
| `is_date_inconsistent` | `TINYINT(1)` | NO | 1,382 |
| `has_no_items` | `TINYINT(1)` | NO | 775; excluded from sales metrics (Checkpoint 1) |
| `has_no_payment` | `TINYINT(1)` | NO | 1 |

### 2.6 `fact_order_item`
**Purpose:** each product line sold. **This is the source of product sales.**
**Grain:** one row per product line within an order. **PK:** (`order_id`, `order_item_id`).
**FKs:** `order_id` → `fact_order`, `product_id` → `dim_product`, `seller_id` → `dim_seller`.

| Column | Type | Null | Reason |
| --- | --- | --- | --- |
| `order_id` | `CHAR(32)` | NO | |
| `order_item_id` | `SMALLINT` | NO | Line number 1–21. `CHECK >= 1`. |
| `product_id` | `CHAR(32)` | NO | |
| `seller_id` | `CHAR(32)` | NO | |
| `shipping_limit_date` | `DATETIME` | NO | Not linked to `dim_date`: 4 values run to 2020 |
| `price` | `DECIMAL(10,2)` | NO | Exact money (see decision 3). Data has at most 2 decimals and max 6,735.00. `CHECK >= 0`. |
| `freight_value` | `DECIMAL(10,2)` | NO | `CHECK >= 0`. 383 rows are 0, likely free shipping. |

### 2.7 `fact_payment`
**Purpose:** how each order was paid. **Grain:** one row per payment record within an order.
**PK:** (`order_id`, `payment_sequential`). **FKs:** `order_id` → `fact_order`.

| Column | Type | Null | Reason |
| --- | --- | --- | --- |
| `order_id` | `CHAR(32)` | NO | |
| `payment_sequential` | `SMALLINT` | NO | 1–29. `CHECK >= 1`. |
| `payment_type` | `VARCHAR(20)` | NO | `CHECK` limits it to the 5 types in the data, including `not_defined` |
| `payment_installments` | `SMALLINT` | NO | `CHECK >= 0`, **not** `>= 1`: 2 real rows have 0 installments (flagged, kept) |
| `payment_value` | `DECIMAL(10,2)` | NO | Max 13,664.08. `CHECK >= 0`. |
| `is_zero_value` | `TINYINT(1)` | NO | 9 |
| `is_zero_installments` | `TINYINT(1)` | NO | 2 |

### 2.8 `fact_review`
**Purpose:** customer review scores. **Grain:** one row per review record, meaning one (`review_id`, `order_id`) pair.
**PK:** `review_key` (surrogate, `AUTO_INCREMENT`). **Unique:** (`review_id`, `order_id`). **FKs:** `order_id` → `fact_order`.

| Column | Type | Null | Reason |
| --- | --- | --- | --- |
| `review_key` | `INT AUTO_INCREMENT` | NO | Needed because `review_id` repeats: 789 IDs on 1,603 rows |
| `review_id` | `CHAR(32)` | NO | Kept as a normal column so it can be traced back to the source |
| `order_id` | `CHAR(32)` | NO | |
| `review_score` | `TINYINT` | NO | `CHECK BETWEEN 1 AND 5` |
| `review_creation_date` | `DATETIME` | NO | **Not DATE:** 85 rows have a time other than midnight (verified) |
| `review_answer_timestamp` | `DATETIME` | NO | |
| `is_shared_review_id` | `TINYINT(1)` | NO | 1,603 |

### 2.9 `etl_quality_log`
**Purpose:** the audit trail of the cleaning step, loaded from `data/processed/etl_quality_log.csv`.
**Grain:** one row per cleaning step per file. **PK:** `log_id` (surrogate). **Unique:** (`file_name`, `step_name`).

| Column | Type | Null | Reason |
| --- | --- | --- | --- |
| `log_id` | `INT AUTO_INCREMENT` | NO | Keeps the original step order |
| `file_name` | `VARCHAR(40)` | NO | Renamed from CSV column `file`, which is a MySQL keyword |
| `step_name` | `VARCHAR(60)` | NO | Renamed from `step` for consistency |
| `rows_before` | `INT` | NO | |
| `rows_after` | `INT` | NO | `CHECK (rows_after = rows_before - rows_dropped)` |
| `rows_dropped` | `INT` | NO | |
| `rows_flagged` | `INT` | NO | |
| `note` | `VARCHAR(255)` | YES | 16 steps have no note; the longest is 81 characters |

## 3. Index plan

There are two kinds of index, and they live in different places in `sql/01_schema.sql`:

**a) Indexes created inside `CREATE TABLE`**, because keys need them:

| Index | Columns | Why |
| --- | --- | --- |
| Primary keys | as listed above | Uniqueness, and fast lookup by ID |
| `uq_review_id_order` | `fact_review (review_id, order_id)` | Enforces the true grain of reviews |
| `uq_log_file_step` | `etl_quality_log (file_name, step_name)` | One log row per step |
| `idx_order_customer` | `fact_order (customer_id)` | Supports FK and the order → customer join |
| `idx_order_purchase_date` | `fact_order (order_purchase_date)` | Supports FK and the join to `dim_date` |
| `idx_item_product`, `idx_item_seller` | `fact_order_item (product_id)`, `(seller_id)` | Support FKs; product and seller joins |
| `idx_review_order` | `fact_review (order_id)` | Supports FK; the order → review join |

InnoDB **requires** an index on every foreign key column and creates one automatically if you don't. I name them explicitly so they show up clearly in `EXPLAIN`. The `order_id` foreign keys on items and payments need no extra index, because `order_id` is the first column of their primary key.

**b) Analysis indexes in a separate section at the end of the file.** These exist only to speed up expected queries, so they can be dropped and re-added to show `EXPLAIN` before and after:

| Index | Columns | Expected use |
| --- | --- | --- |
| `idx_order_purchase_ts` | `fact_order (order_purchase_timestamp)` | Date-range filters and monthly trends |
| `idx_order_status_purchase` | `fact_order (order_status, order_purchase_timestamp)` | "Delivered orders in a period" and other status filters. Status alone has only 8 values (97% are `delivered`), so on its own it would rarely help; paired with the date it does. |
| `idx_customer_unique` | `dim_customer (customer_unique_id)` | Repeat customers, RFM and cohorts all group by the real person |
| `idx_customer_state` | `dim_customer (customer_state)` | Sales by state, state filters |
| `idx_seller_state` | `dim_seller (seller_state)` | Delivery delay by seller state |
| `idx_product_category_en` | `dim_product (product_category_name_english)` | Category rankings and filters |

**For the `EXPLAIN` demo:** the join columns (order, customer, product and seller IDs) are already indexed by their keys. So the clearest before/after examples are filters on purchase date, status and `customer_unique_id`.

## 4. Design decisions and trade-offs

1. **Star schema, not one big table.** Facts (orders, items, payments, reviews) hold events and money. Dimensions (customer, product, seller, date) hold descriptions. Each fact keeps its own grain, which prevents the classic mistake of joining items to payments and double-counting money. The cost is that queries need joins, which indexes make cheap.

2. **Natural keys, with a surrogate key only where needed.** Olist's own IDs are unique and already appear in every file, so they work as primary keys and the CSVs load without lookups. Items and payments use composite keys that match their grain exactly. **Reviews get a surrogate key (`review_key`)** because profiling showed `review_id` is reused across orders. The real uniqueness, (`review_id`, `order_id`), is still enforced with a UNIQUE constraint.

3. **`DECIMAL(10,2)` for money, never FLOAT.** FLOAT stores approximations: 0.1 + 0.2 is not exactly 0.3. Summing 112,650 prices in FLOAT could drift by cents and break the reconciliation to 13,591,643.70 BRL. DECIMAL is exact. `(10,2)` allows values up to 99,999,999.99; the largest single payment is 13,664.08.

4. **Text for zip codes, `CHAR(2)` for states.** A zip prefix is a label, not a quantity: nobody adds zip codes. Storing it as a number would turn `09790` into `9790`. A CHECK constraint requires exactly 5 digits.

5. **`VARCHAR` + `CHECK` instead of `ENUM` for status and payment type.** Both restrict values. An ENUM sorts by its internal position rather than alphabetically, and adding a value means altering the table. A CHECK constraint behaves like plain text and is easy to explain.

6. **A generated column links orders to `dim_date`.** `order_purchase_date` is computed by MySQL from the timestamp, so it can never disagree with it, and the loader cannot get it wrong. Joining on `DATE(order_purchase_timestamp)` instead would be slower, because wrapping a column in a function stops MySQL from using its index.

7. **`dim_date` covers whole years 2016–2018 (1,096 days).** This was decided at Checkpoint A. It covers every purchase, delivery, estimated-delivery and review date, and whole years are tidier in Tableau. Only the purchase date has an FK. The 4 shipping-limit dates in 2020 fall outside, and that column is not linked.

8. **Customer dimension at `customer_id` grain, as the architecture specifies.** Because `customer_id` is one-per-order, the real person is the indexed `customer_unique_id` column. A separate "person" table would be cleaner in theory but adds a table with no extra attributes. Repeat-customer queries simply group by `customer_unique_id`.

9. **Foreign keys use `ON DELETE RESTRICT` and `ON UPDATE RESTRICT`.** In an analytics database, deleting a customer should never silently delete their orders (CASCADE) or leave orders pointing at nothing (SET NULL). RESTRICT makes any such attempt fail. The loader reloads everything from the CSVs instead of editing rows: it empties child tables first and then parents, and loads parents first. Foreign-key checks stay **on** during inserts, so a bad key stops the load.

10. **CHECK constraints only where the data supports them.** `price >= 0` holds (minimum 0.85). `installments >= 1` would be the textbook rule but would reject 2 real rows, so it is `>= 0`, and the rows are flagged instead. Weight is not required to be positive, because 4 products weigh 0. MySQL 8.0.16+ enforces CHECK constraints; older versions silently ignored them.

11. **Store facts, compute metrics later.** Delivery delay, delivery time and per-order review averages are **not** stored as columns. They are derived in Phase 3 views, so each definition lives in one place (architecture section 8) and cannot go stale.

12. **Not loaded:** the geolocation file (out of MVP scope) and the translation file (already merged into `dim_product`). The free-text review comments were dropped in Phase 1.

13. **Collation caveat.** `utf8mb4_0900_ai_ci` ignores accents and case when comparing text, so `são paulo` and `sao paulo` are treated as the same city. That is harmless for IDs (lowercase hex) and states, but `COUNT(DISTINCT seller_city)` may come out slightly lower in MySQL than in pandas. Since we only map by state, this is accepted and documented rather than worked around.

## 5. Constraints checked against the cleaned data

| Constraint | What the data shows | Safe? |
| --- | --- | --- |
| IDs fit `CHAR(32)` | All IDs are exactly 32 lowercase hex characters | ✅ |
| Money fits `DECIMAL(10,2)` | At most 2 decimals; at most 5 digits before the point | ✅ |
| `price >= 0`, `freight_value >= 0`, `payment_value >= 0` | Minimums 0.85 / 0.00 / 0.00 | ✅ |
| `payment_installments >= 0` | Minimum 0 (2 rows) | ✅ |
| `order_item_id >= 1`, `payment_sequential >= 1` | Minimum 1 | ✅ |
| `review_score BETWEEN 1 AND 5` | Values 1–5 only | ✅ |
| Zip `REGEXP '^[0-9]{5}$'` | All customer and seller zips are 5 digits | ✅ |
| `order_status IN (8 values)` | approved, canceled, created, delivered, invoiced, processing, shipped, unavailable | ✅ |
| `payment_type IN (5 values)` | boleto, credit_card, debit_card, not_defined, voucher | ✅ |
| Flags `IN (0, 1)` | Only `True`/`False` in the CSVs | ✅ |
| `UNIQUE (review_id, order_id)` | No duplicate pairs | ✅ |
| `UNIQUE (file_name, step_name)` | No duplicate pairs in the log | ✅ |
| `order_estimated_delivery_date` as DATE | 0 non-midnight values | ✅ |
| Every purchase date inside `dim_date` | 2016-09-04 to 2018-10-17, inside 2016–2018 | ✅ |
| Text lengths | Longest values: city 40, category 46, note 81 | ✅ |

## 6. Implementation notes (Checkpoint B)

**No changes to the approved design.** Every table, type, key, constraint and index was created as written above. These are details of *how* it is built and loaded:

- **Schema script:** `sql/01_schema.sql` drops and recreates the database, so it can be re-run from scratch. It ran cleanly twice. MySQL 9.6 accepted the CHECK constraints, including `REGEXP_LIKE` for zips, and the foreign key on the generated `order_purchase_date` column. A test insert of zip `9790` was rejected by `chk_customer_zip`, and `09790` was accepted.
- **Stable surrogate keys:** `review_key` and `log_id` are `AUTO_INCREMENT`, but the loader fills them in itself with the row's position in the processed CSV (1, 2, 3 ...). They are therefore identical on every reload, which is what makes the `CHECKSUM TABLE` comparison after a reload meaningful.
- **Generated column:** the loader never writes `order_purchase_date`. MySQL computes it, and validation confirms it equals `DATE(order_purchase_timestamp)` for every order.
- **Reload strategy:** `src/02_load_mysql.py` runs as one transaction. It deletes rows from children to parents, inserts from parents to children with foreign-key checks on, runs in strict SQL mode, and commits only at the end. A deliberately bad row (review score 9) was rejected with its CSV row number, and the whole load rolled back with the previous data intact.
- **Money path:** prices are read from the CSV as text and converted to `Decimal`, never `float`. `SUM(price)` in MySQL equals the CSV total exactly: 13,591,643.70 BRL.
- **Database user:** the project connects as `retailiq_app`, which has privileges on `retailiq.*` only and no server-wide rights. Credentials live in `.env`, which is not committed.

**Loaded row counts:**

| Table | Rows |
| --- | ---: |
| `dim_date` | 1,096 |
| `dim_customer` | 99,441 |
| `dim_product` | 32,951 |
| `dim_seller` | 3,095 |
| `fact_order` | 99,441 |
| `fact_order_item` | 112,650 |
| `fact_payment` | 103,886 |
| `fact_review` | 99,224 |
| `etl_quality_log` | 43 |
| **Total** | **551,827** |
