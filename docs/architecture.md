# RetailIQ: Final Architecture

*End-to-end e-commerce analytics project · Olist dataset · Python, MySQL, SQL, Tableau Public*

## 1. What this project is

RetailIQ turns the public Olist Brazilian e-commerce dataset into business insights. You clean the raw CSV files with Python, store them in a MySQL database, answer business questions with SQL, and present the results in four Tableau Public dashboards.

This is a portfolio project. The goal is to show that you can run a full analytics workflow: messy data goes in, trustworthy numbers come out, and clear recommendations come at the end. It is not meant to be a production system.

**The pipeline in one line:**

Olist CSVs → Python ETL → MySQL → SQL analysis → CSV exports → Tableau Public → Insights report

## 2. Business questions

Every SQL query and every dashboard chart should help answer one of these. If it doesn't, cut it.

1. How much are we selling, and how are sales changing over time?
2. Which products and categories generate the most sales?
3. Which customers come back to buy again, and how valuable are they?
4. Which sellers perform well or poorly?
5. Where do deliveries run late?
6. Do late deliveries lead to lower review scores?

## 3. Scope

| In scope | Out of scope |
| --- | --- |
| Python cleaning and validation | Machine learning or predictions |
| MySQL database with related tables | Website, backend server or REST API |
| 25 to 30 SQL business queries | Live payment or inventory data |
| Four Tableau Public dashboards | Cloud deployment |
| Business insights report | Profit, margin or stock analysis (the data does not support it) |
| GitHub repository with documentation | Text analysis of Portuguese review comments |

These out-of-scope items can be future upgrades. Adding them now would make the project bigger without making the core analytics stronger.

## 4. Technology stack

| Layer | Tool | Job |
| --- | --- | --- |
| Source data | Olist CSV files (Kaggle) | Raw input |
| Data processing | Python, Pandas, NumPy | Clean, validate, transform |
| Database | MySQL | Store structured, connected tables |
| Analysis | SQL | Calculate business metrics |
| Visualisation | Tableau Public (works on Mac) | Four interactive dashboards |
| Development | VS Code, Jupyter | Coding and exploration |
| Version control | Git, GitHub | Track and publish the project |

## 5. Architecture

### 5.1 Pipeline stages

| Stage | What happens | Output |
| --- | --- | --- |
| 1. Profile | Read all CSVs and check sizes, nulls, duplicates, date ranges | Profiling notebook, list of cleaning rules |
| 2. Clean (Python) | Fix types, handle missing values, remove true duplicates, translate category names | Cleaned data files |
| 3. Load (MySQL) | Create tables with keys, load cleaned data | Populated database |
| 4. Analyse (SQL) | Write business queries, build reporting views | SQL files and views |
| 5. Export | Save each reporting view as a CSV at the correct level of detail | Dashboard export files |
| 6. Visualise (Tableau Public) | Build four dashboards from the export files | Published dashboards |
| 7. Report | Turn findings into recommendations | Insights report |

### 5.2 Why CSV exports sit between MySQL and Tableau

Tableau Public cannot connect to databases such as MySQL. It only reads files and a few cloud sources: Excel, text files like CSV, JSON, PDF, spatial files, statistical files, OData and Google Sheets. So MySQL stays your analysis engine, and clean CSV files become the handoff to Tableau.

What this means in practice:

- Each dashboard gets its own export file(s), made from SQL views.
- Tableau Public has no live refresh. If the data changes, re-export and republish by hand.
- Everything you publish, including the data, is public. This is fine for a public dataset.
- Tableau Public allows up to 15 million rows. Your largest export will be around 100,000 rows, so size is not a concern.

**Important:** the same rule that applies in SQL applies in Tableau. Never join order items, payments and reviews and then add up values, because one order can have many rows in each table and totals get inflated. Export files that are already aggregated at the right level, and avoid joining them again inside Tableau.

## 6. The data

Olist has nine CSV files covering about 100,000 orders placed between 2016 and 2018.

| File | What it holds |
| --- | --- |
| orders | One row per order: status, purchase date, delivery dates, customer |
| order\_items | One row per product in an order: product, seller, price, freight |
| order\_payments | Payment type, installments and amount (an order can have several) |
| order\_reviews | Review score and timestamps (an order can have more than one) |
| customers | Customer location and two IDs (see below) |
| products | Product category, weight and size |
| sellers | Seller location |
| product\_category\_name\_translation | Portuguese to English category names |
| geolocation | Zip code coordinates (large, with many duplicates) |

### Things to know before you start

- **Two customer IDs.** `customer_id` is created fresh for every order. `customer_unique_id` identifies the real person. Use `customer_unique_id` for anything about repeat customers.
- **Few repeat customers.** Only a small share of customers (roughly 3%) order more than once. This limits what customer analysis can show, and the report should say so openly.
- **Uneven dates.** 2016 has very few orders and the end of the data is cut off in 2018. Exclude or clearly mark partial months in trend charts.
- **Missing delivery dates.** Orders that were not delivered have no delivery date, so delivery metrics only use delivered orders.
- **Currency is Brazilian Real (BRL).** Label it on every dashboard.
- **Geolocation file is skipped in the MVP.** It has about a million rows with many duplicates. State-level maps from the customer and seller state columns are enough.

Verify each of these facts when you profile the files. The data should decide your cleaning rules, not assumptions.

## 7. Database design

Instead of one giant table, the data is split into related tables. Cleaning happens in Python, and only cleaned data is loaded into MySQL. The original CSVs stay untouched in `data/raw` as your audit copy.

### 7.1 Tables and their level of detail

| Table | Type | One row per |
| --- | --- | --- |
| `fact_order` | Fact | Order (status, purchase and delivery dates, customer) |
| `fact_order_item` | Fact | Product line within an order (product, seller, price, freight) |
| `fact_payment` | Fact | Payment record within an order |
| `fact_review` | Fact | Review record |
| `dim_customer` | Dimension | `customer_id` (includes `customer_unique_id`, city, state) |
| `dim_product` | Dimension | Product (English category, weight, size) |
| `dim_seller` | Dimension | Seller (city, state) |
| `dim_date` | Dimension | Calendar date |
| `etl_quality_log` | Support | Cleaning step (rows before and after, issue counts) |

Write down the level of detail (the grain) of every table in `docs/dataset.md`. Most wrong numbers in analytics projects come from mixing grains.

### 7.2 Design rules

- Order items, payments and reviews are summed or averaged **separately, at order level**, before they are combined.
- Use primary keys, foreign keys and proper data types on every table.
- Check whether `review_id` is truly unique. If not, add a surrogate key to `fact_review`.
- Add indexes on columns used for joins and filters (order ID, customer ID, seller ID, product ID, purchase date). Compare a slow query with `EXPLAIN` before and after to show the effect.
- Store dates as proper date and datetime values.

## 8. Metric definitions

Two analysts can get different answers from the same data if they define terms differently. These definitions apply everywhere: SQL, exports, Tableau and the report.

### 8.1 Which orders count?

- **Sales metrics** count all orders except those with status `canceled` or `unavailable`, and except orders with no items (`has_no_items`; 8 such orders remain after the status rule). *Decided at Checkpoint 1.*
- **Delivery and review metrics** use only `delivered` orders that have a delivery date.
- The order status chart shows all statuses.

If you change this rule, change it everywhere and note it in the README.

### 8.2 Core metrics

| Metric | Definition |
| --- | --- |
| Product sales | Sum of item prices (freight excluded) |
| Freight value | Sum of shipping charges |
| Orders | Count of distinct order IDs |
| Average order value (AOV) | Product sales ÷ distinct orders (freight excluded) |
| Unique customers | Count of distinct `customer_unique_id` |
| Repeat customer rate | Customers with 2 or more orders ÷ all customers with at least 1 order |
| Delivery delay (days) | Actual delivery date − estimated delivery date. Positive means late |
| On-time rate | Share of delivered orders with delay of 0 days or less |
| Delay bucket | On time or early, 1 to 3 days late, or 4 or more days late |
| Delivery time (days) | Actual delivery date − purchase date |
| Review score per order | Average of that order's review scores, so each order counts once |
| Seller performance | Product sales, order count, average review score and late-delivery rate per seller |

**Notes:**

- Payment values are analysed separately from item sales. They will not match exactly because of vouchers and installments. Document the difference rather than hiding it.
- When ranking sellers, set a minimum order count (for example 30) so tiny sellers do not distort the results.

### 8.3 Customer segments (RFM)

RFM is a rule-based way to group customers. It describes past behaviour. It does not predict the future.

- **Snapshot date:** the last order date in the dataset plus one day. Never use today's date.
- **Recency:** days between the customer's last order and the snapshot date.
- **Frequency:** number of orders.
- **Monetary:** total product sales.

Because most customers order only once, normal quintile scoring does not work well. Use simple rules instead. These thresholds are a starting point and can be adjusted after you see the real distribution.

| Segment | Starting rule |
| --- | --- |
| Champions | 2 or more orders, last order within 180 days of the snapshot |
| Loyal | 2 or more orders, last order more than 180 days ago |
| New | 1 order within the last 90 days |
| Cooling | 1 order, 91 to 365 days ago |
| Lapsed | 1 order, more than 365 days ago |

Add a separate **high-value flag** for the top 20% of customers by spend, so value and recency can be viewed together.

## 9. Dashboards and export files

Each dashboard is built from export files at a known level of detail. Names and columns can be adjusted while you build.

| Dashboard | What it shows | Export file | One row per |
| --- | --- | --- | --- |
| 1. Executive Sales Overview | Sales, orders, AOV, customers, monthly trend, order status, sales by state | `exec_monthly_sales.csv` | Month |
|  |  | `order_status_summary.csv` | Month and status |
|  |  | `sales_by_state.csv` | State and month |
| 2. Product and Category Performance | Top products and categories, demand over time, freight cost | `category_monthly.csv` | Category and month |
|  |  | `top_products.csv` | Product |
| 3. Customer Intelligence | Repeat rate, purchase frequency, customer value, RFM segments, cohorts | `customer_summary.csv` | `customer_unique_id` |
|  |  | `customer_cohorts.csv` | Cohort month and months since first order |
| 4. Seller, Delivery and Satisfaction | Seller ranking, delay by state, review score by delay bucket | `seller_summary.csv` | Seller |
|  |  | `order_delivery_review.csv` | Order (delivered only) |

Dashboard guidelines:

- State the currency (BRL) and the metric definitions on the dashboard itself.
- Add filters for date range and state where they make sense.
- Annotate or exclude partial months.
- Use at least one Tableau feature that shows skill, such as an LOD expression or a parameter.

## 10. SQL analysis plan

Target: 25 to 30 queries, each tied to a business question.

| File | Focus | Queries |
| --- | --- | --- |
| `01_schema.sql` | Tables, keys, indexes | n/a |
| `02_data_quality.sql` | Nulls, duplicates, orphan keys, date checks | 4 |
| `03_sales_analysis.sql` | Revenue, monthly trend, month-over-month growth, order status | 6 |
| `04_product_analysis.sql` | Top products and categories, share of sales, freight ratio | 5 |
| `05_customer_analysis.sql` | Repeat rate, RFM, cohorts, customer value | 6 |
| `06_seller_delivery_analysis.sql` | Seller ranking, delays, on-time rate, review score by delay | 7 |

Skills the queries should demonstrate:

- Multi-table joins done at the correct level of detail
- CTEs (`WITH` clauses)
- Window functions: `RANK`, `LAG`, running totals, `NTILE`
- A cohort or retention query
- `CASE` logic for buckets and segments
- Views that feed the CSV exports
- Indexes and an `EXPLAIN` comparison

## 11. Data quality and validation

The cleaning script writes a quality summary to `etl_quality_log` and a report file. It covers:

- Rows read from each file and rows kept
- Duplicate records found and removed
- Missing values by column
- Orders with missing delivery dates, by status
- Review records that share an order or an ID
- Orphan keys (for example, items pointing to a missing product)

The `tests/` folder holds checks that prove the numbers are right:

- Row counts match between the CSV files and MySQL tables.
- Total product sales are identical in pandas, MySQL and the export CSVs, and match the KPI shown in Tableau.
- No duplicate primary keys and no orphan foreign keys.
- Every delivered order has a delivery date or is flagged `is_delivered_without_date` (8 orders in the raw data have no date). *Decided at Checkpoint 1.*
- The gap between item sales and payment totals is measured and documented.

This reconciliation is one of the strongest things to talk about in an interview.

## 12. Folder structure

*Updated in Phase 3 to show the files that now exist. Items marked (planned) are not built yet.*

```
RetailIQ/
├── data/
│   ├── raw/                   # Original Olist CSVs (not on GitHub)
│   ├── processed/             # Cleaned data (not on GitHub)
│   └── dashboard_exports/     # CSVs for Tableau, written by 03_export_csv.py
├── notebooks/
│   ├── 01_data_profiling.ipynb
│   └── 02_exploratory_analysis.ipynb   # (planned)
├── src/
│   ├── 01_clean.py
│   ├── 02_load_mysql.py
│   ├── 03_export_csv.py       # reporting views -> dashboard CSVs
│   ├── 04_validate.py         # CSV, MySQL load (--mysql) and view (--views) checks
│   ├── db.py                  # shared MySQL connection, runs .sql files
│   └── run_queries.py         # runs and times Q01-Q28, records results in the SQL catalog
├── sql/
│   ├── 01_schema.sql
│   ├── 02_data_quality.sql
│   ├── 03_sales_analysis.sql
│   ├── 04_product_analysis.sql
│   ├── 05_customer_analysis.sql
│   ├── 06_seller_delivery_analysis.sql
│   ├── 07_reporting_views.sql      # vw_ views: every metric rule in one place
│   └── 08_index_performance.sql    # EXPLAIN ANALYZE with and without indexes
├── tableau/
│   └── screenshots/           # One image per dashboard (planned)
├── reports/
│   ├── data_quality_report.md
│   ├── findings_draft.md      # Phase 3 findings, to verify
│   └── business_insights.md   # (planned)
├── tests/
│   └── test_exports.py        # pytest reconciliation of the exports
├── docs/
│   ├── project_vision.md      # (planned)
│   ├── architecture.md
│   ├── dataset.md             # Grain of each table, metric rules
│   ├── schema.md              # MySQL schema design
│   ├── sql_catalog.md         # Views, 28 queries with results, export plan, change log
│   ├── index_performance.md   # Index demonstration and explanation
│   └── tableau_handoff.md     # Data dictionary for the export files
├── .env.example
├── .gitignore
├── requirements.txt
└── README.md
```

A Tableau workbook file only stores the paths to data files on your own computer, so it stops working for others once the data is excluded from GitHub. Instead, put the Tableau Public link and dashboard screenshots in the README.

## 13. Limitations and honest claims

State these in the README and the report:

- **No profit or margin.** Product purchase costs are not in the data. Call it sales, never profit.
- **No inventory or stockout insights.** There are no stock records.
- **Historical data only.** Nothing here is real-time, and results describe 2016 to 2018, not today's market.
- **Incomplete periods.** 2016 is sparse and late 2018 is cut off.
- **Few repeat customers.** Customer segments are descriptive and rest on a small group of repeaters.
- **Delivery metrics cover delivered orders only.**
- **Tableau Public is manual and public.** No live refresh, and published work is visible to everyone.

## 14. Publishing, licence and security

- Keep raw and processed data out of GitHub, since the files are large. Link to the Kaggle page instead.
- Credit Olist in the README. The dataset is licensed CC BY-NC-SA 4.0 (confirm on the Kaggle page), so keep the project non-commercial and share any adapted data under the same terms.
- Decide whether to commit the small export CSVs. If you do, include the attribution. *Decided at Phase 3 Checkpoint C: the 7 exports under 5 MB are committed, with the attribution in `data/dashboard_exports/README.md`. `customer_summary.csv` and `order_delivery_review.csv` are over 5 MB, so they are git-ignored and rebuilt by the export script.*
- Never commit credentials. Store the MySQL password in a `.env` file that is listed in `.gitignore`, and provide `.env.example` with placeholder values.
- Pin library versions in `requirements.txt` so someone else can reproduce your setup.

## 15. Timeline (20 days)

| Days | Work | Done when |
| --- | --- | --- |
| 1 to 4 | Download data, profile files, write cleaning script | Quality report exists and cleaned files are produced |
| 5 to 7 | Design schema, load MySQL, add keys | Row counts reconcile |
| 8 to 12 | Write and validate SQL queries, build views | 25 to 30 queries and all tests pass |
| 13 to 17 | Export CSVs, build four Tableau dashboards, publish | Dashboards live and totals match SQL |
| 18 to 20 | Insights report, README, screenshots, final cleanup | Repository is understandable by a stranger |

Dashboards usually take longer than expected, so protect days 13 to 17 and do not borrow from them.

## 16. Deliverables checklist

- [ ] Python ETL scripts that run from start to finish
- [ ] Data quality report
- [ ] MySQL schema with keys, constraints and indexes
- [ ] 25 to 30 SQL queries across the five analysis files
- [ ] Reporting views and dashboard export CSVs
- [ ] Validation tests with totals reconciled
- [ ] Four published Tableau Public dashboards
- [ ] Business insights report with at least three findings and recommendations
- [ ] README with setup steps, metric definitions, limitations, Tableau link and screenshots

## 17. Next step

Create the folder structure, download the Olist dataset and profile all nine CSV files. Write the MySQL schema only after profiling, so the real data shapes your design.
