# Index demonstration: what the analysis indexes do (and do not do)

Script: [sql/08_index_performance.sql](../sql/08_index_performance.sql). Run on MySQL 9.6, on the development Mac, with the full dataset loaded.

## 1. What was tested

`sql/01_schema.sql` has two kinds of index (see [schema.md](schema.md) section 3):

- **Key indexes** (primary keys, unique keys, and the indexes behind foreign keys). Foreign keys need these, so they were **never dropped**.
- **6 analysis indexes** in section 5 of the schema, added only for speed. These were dropped and re-created for the test: `idx_order_purchase_ts`, `idx_order_status_purchase`, `idx_customer_unique`, `idx_customer_state`, `idx_seller_state`, `idx_product_category_en`.

Queries tested:

| ID | Query | Why it was chosen |
| --- | --- | --- |
| I01 | **Q13**: top 5 categories with a 3-month moving average | Heaviest of the 28 queries (7.4 s) |
| I02 | **Q23**: seller sales by decile | Second heaviest (4.6 s, level with Q22 and Q27) |
| I03 | Orders by status on Black Friday 2017 (one day) | Extra: a *selective* date filter, the job `idx_order_purchase_ts` was built for |
| I04 | Order history of one person (`customer_unique_id`) | Extra: a *selective* lookup, the job `idx_customer_unique` was built for |

**Method.** Each query was run once to warm the cache, then 3 more times. The table shows the median wall-clock time. `EXPLAIN ANALYZE` was run once on each query to get the plan, meaning which steps MySQL took, how many rows each step read, and how long each step took. `EXPLAIN ANALYZE` adds some overhead of its own, so its times are a little higher.

## 2. Results

| ID | Query | With indexes | Without | Change | What changed in the plan |
| --- | --- | ---: | ---: | --- | --- |
| I01 | Q13 (heaviest) | 7.29 s | 7.06 s | **none** (run-to-run noise) | `dim_product` is read through `idx_product_category_en` instead of the whole table. It still reads all 32,951 products, so nothing is saved. |
| I02 | Q23 (2nd heaviest) | 4.85 s | 4.76 s | **none** (noise) | Same small switch on `dim_product`. Everything else is identical. |
| I03 | Black Friday orders | 1.8 ms | 19.0 ms | **about 10× faster** | With the index, MySQL reads just the 1,176 orders from that day (an "index range scan"). Without it, it reads all 99,441 orders and throws away 98,265. |
| I04 | One person's orders | 0.07 ms | 13.9 ms | **about 200× faster** | With the index, MySQL jumps straight to the person's 17 rows (an "index lookup"). Without it, it scans all 99,441 customer rows to find them. |

(I03 and I04 times are from `EXPLAIN ANALYZE`, because the wall-clock time of a query this fast is mostly network round trip.)

### The plans that changed (I03 and I04)

```
I03 WITH:     Index range scan on fact_order using idx_order_purchase_ts   rows=1,176   0.17..1.6 ms
I03 WITHOUT:  Table scan on fact_order                                     rows=99,441  0.04..14.8 ms
              -> Filter on order_purchase_timestamp                        keeps 1,176

I04 WITH:     Covering index lookup on c using idx_customer_unique         rows=17      0.006 ms
I04 WITHOUT:  Table scan on c (dim_customer)                               rows=99,441  10.7 ms
              -> Filter on customer_unique_id                              keeps 17
```

In both cases, the second step (joining each order or customer to its other table) already used a key index, `PRIMARY` or `idx_order_customer`, and did not change.

## 3. What this means, in plain language

**An index is like the index at the back of a book.** If you want the pages about one topic, the index takes you straight there instead of reading the whole book. But if the task is "count every word in the book", the index is no help, because you have to read every page anyway.

- **Q13 and Q23 are "read the whole book" queries.** They add up sales across *every* item of *every* order. No filter narrows the data down, so an index has nothing to skip. MySQL used a different access path for one small table, but it still read every row, and the time did not move.
- **I03 and I04 are "find one topic" queries.** They need about 1% or less of the rows, and that is exactly where the indexes cut the work by 10 to 200 times. Dashboards with date or customer filters, and lookups like "show me this customer", benefit in the same way.

**Where Q13's 7 seconds actually go.** The plan shows that the time is spent *building the views*, not finding rows:

- `vw_order` totals items, payments and reviews in three separate CTEs, about 0.3 s each, then joins them to 99,441 orders.
- `vw_order_item` joins that result to 112,650 item lines.
- Q13 uses `vw_category_monthly` twice (for the top 5, then for the monthly rows), and **MySQL builds the whole stack once for each use**, so the work is done twice.

Two rewrites were tested and **neither helped** (7.39 s vs 7.29 s and 7.34 s, with identical results). One read the view only once through a CTE; the other added a `NO_MERGE` hint. MySQL still rebuilt `vw_order` for each use. A real speed-up would require **storing** the summary, for example a `rpt_order` table filled once after each load. That is a design change, and it is not needed at this size: the slowest query takes 7 seconds and the exports run once. It is recorded here as a possible future improvement, not made.

**Interview summary:** indexes speed up queries that *find* a few rows, not queries that *add up* all of them. To speed up full-table summaries, you store pre-computed results instead.

## 4. Restored to the schema-defined state

After the test, the 6 indexes were re-created with the exact statements from `sql/01_schema.sql` section 5. The two sets of statements were compared with `diff` and are identical. The index list was then read from `information_schema.statistics` and compared with a snapshot taken **before** the test. The two lists are identical: 22 indexes, same names, columns, order and uniqueness.

| Table | Index | Columns | Kind |
| --- | --- | --- | --- |
| dim_customer | PRIMARY | customer_id | primary key |
| dim_customer | idx_customer_state | customer_state | analysis |
| dim_customer | idx_customer_unique | customer_unique_id | analysis |
| dim_date | PRIMARY | date_key | primary key |
| dim_product | PRIMARY | product_id | primary key |
| dim_product | idx_product_category_en | product_category_name_english | analysis |
| dim_seller | PRIMARY | seller_id | primary key |
| dim_seller | idx_seller_state | seller_state | analysis |
| etl_quality_log | PRIMARY | log_id | primary key |
| etl_quality_log | uq_log_file_step | file_name, step_name | unique key |
| fact_order | PRIMARY | order_id | primary key |
| fact_order | idx_order_customer | customer_id | foreign key (`fk_order_customer`) |
| fact_order | idx_order_purchase_date | order_purchase_date | foreign key (`fk_order_purchase_date`) |
| fact_order | idx_order_purchase_ts | order_purchase_timestamp | analysis |
| fact_order | idx_order_status_purchase | order_status, order_purchase_timestamp | analysis |
| fact_order_item | PRIMARY | order_id, order_item_id | primary key, also backs `fk_item_order` |
| fact_order_item | idx_item_product | product_id | foreign key (`fk_item_product`) |
| fact_order_item | idx_item_seller | seller_id | foreign key (`fk_item_seller`) |
| fact_payment | PRIMARY | order_id, payment_sequential | primary key, also backs `fk_payment_order` |
| fact_review | PRIMARY | review_key | primary key |
| fact_review | idx_review_order | order_id | foreign key (`fk_review_order`) |
| fact_review | uq_review_id_order | review_id, order_id | unique key |

To check this yourself, run PART 5 of `sql/08_index_performance.sql`. It lists the same 22 rows.
