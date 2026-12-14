# RetailIQ

End-to-end e-commerce analytics project on the public **Olist Brazilian E-Commerce** dataset (about 100k orders, 2016–2018, currency **BRL**).

Messy CSVs go in. Trustworthy, reconciled numbers and clear business recommendations come out.

## Pipeline

```
Olist CSVs -> Python ETL (pandas) -> MySQL -> SQL analysis -> CSV exports -> Tableau Public -> Insights report
```

Tableau Public cannot connect to MySQL, so the dashboards are built from aggregated CSV exports.

## Business questions

1. How much are we selling, and how are sales changing over time?
2. Which products and categories generate the most sales?
3. Which customers come back to buy again, and how valuable are they?
4. Which sellers perform well or poorly?
5. Where do deliveries run late?
6. Do late deliveries lead to lower review scores?

## Project status

- [x] Phase 0: Project setup
- [x] Phase 1: Data profiling, cleaning and validation
- [x] Phase 2: MySQL schema, load and load validation
- [ ] Phase 3: SQL analysis (25–30 queries)
- [ ] Phase 4: CSV exports and Tableau Public dashboards
- [ ] Phase 5: Business insights report

## Setup (macOS)

```bash
# 1. Clone and enter the project
git clone <repo-url> RetailIQ && cd RetailIQ

# 2. Create and activate a virtual environment
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt

# 3. Download the dataset from Kaggle (link below) and put the 9 CSV files
#    directly in data/raw/ (not in a subfolder).

# 4. Copy the environment template, then set MYSQL_PASSWORD in .env (see MySQL setup)
cp .env.example .env
```

## MySQL setup (macOS)

Tested with MySQL Community Server 9.6. MySQL 8.0.16 or newer is required, because older versions ignore CHECK constraints.

1. **Install and start MySQL.** Use either the official installer from dev.mysql.com, which adds a MySQL pane to System Settings, or Homebrew:
   ```bash
   brew install mysql
   brew services start mysql
   ```
   Use only one of the two. Both listen on port 3306.

2. **Create a project user** that can only access the `retailiq` database. Never use root for the project. Choose your own password:
   ```bash
   MYSQL_HISTFILE=/dev/null mysql -u root -p      # this setting keeps the password out of MySQL's history file
   ```
   ```sql
   CREATE USER 'retailiq_app'@'localhost' IDENTIFIED BY 'choose-a-strong-password';
   GRANT SELECT, INSERT, UPDATE, DELETE, CREATE, DROP, ALTER, INDEX, REFERENCES, CREATE VIEW, SHOW VIEW
     ON retailiq.* TO 'retailiq_app'@'localhost';
   ```

3. **Put the same password in `.env`** as `MYSQL_PASSWORD`. The other settings already match `.env.example`. `.env` is git-ignored, so it is never committed.

If the scripts report `Access denied`, the password in `.env` does not match the MySQL user. Run `ALTER USER 'retailiq_app'@'localhost' IDENTIFIED BY '...';` as root with the exact value from `.env`.

## How to run (in order)

```bash
source .venv/bin/activate

# 1. Profiling (optional, read-only): open and run notebooks/01_data_profiling.ipynb
jupyter notebook notebooks/01_data_profiling.ipynb

# 2. Clean raw CSVs -> data/processed/ (safe to re-run; raw files are never changed)
python src/01_clean.py

# 3. Validate the cleaned data (prints PASS/FAIL per check, exit code 1 on any failure)
python src/04_validate.py

# 4. Create the database and tables (WARNING: drops and recreates the retailiq database)
python src/db.py sql/01_schema.sql
#    or, typing the password yourself: mysql -u retailiq_app -p < sql/01_schema.sql

# 5. Load the cleaned CSVs into MySQL (one transaction, safe to re-run)
python src/02_load_mysql.py

# 6. Validate the MySQL load against the CSVs
python src/04_validate.py --mysql
#    add --rerun-loader to reload once more and prove nothing changes
```

`03_export_csv.py` is added in a later phase. The database design is documented in [docs/schema.md](docs/schema.md).

## Data quality in brief

- **0 rows dropped.** No file has exact duplicate rows, so problems are **flagged** with boolean columns (for example `is_date_inconsistent`, `has_no_items`) instead of deleted.
- Product sales are **13,591,643.70 BRL** before and after cleaning, checked by `04_validate.py`.
- Payments exceed price + freight by 165,318.88 BRL. 98% of that is payments on orders that have no items, almost all of them canceled or unavailable. The full breakdown is in [docs/dataset.md](docs/dataset.md).
- `review_id` is not unique in the source data. The review key is `review_id` + `order_id`, and MySQL uses a surrogate `review_key`.
- **MySQL load verified:** 551,827 rows across 9 tables. Row counts, exact decimal totals, null counts, orphans (via `LEFT JOIN`), order statuses and a field-by-field spot check all match the CSVs. A second load produces identical table checksums.
- Details: [reports/data_quality_report.md](reports/data_quality_report.md) and [docs/dataset.md](docs/dataset.md).

## Metric rules

- **Sales metrics** (sales, order count, AOV) exclude `canceled` and `unavailable` orders, **and orders with no items**. That last exclusion was added after profiling and removes 8 more orders (5 created, 2 invoiced, 1 shipped).
- **Delivery and review metrics** use only `delivered` orders that have a delivery date (96,470 orders).
- **Trend charts** use the complete months January 2017 to August 2018. 2016 is sparse, 2016-11 has no orders, and data stops in October 2018.

All metric definitions are in [docs/architecture.md](docs/architecture.md) (section 8).

## Repository layout

See [docs/architecture.md](docs/architecture.md) for the full design.

| Folder | Contents |
| --- | --- |
| `data/raw/` | Original Olist CSVs (not on GitHub) |
| `data/processed/` | Cleaned CSVs (not on GitHub) |
| `notebooks/` | Profiling and exploration notebooks |
| `src/` | ETL and validation scripts |
| `sql/` | Schema and analysis queries |
| `reports/` | Data quality report and insights report |
| `docs/` | Architecture, dataset notes and cleaning rules |

## Data and attribution

Data: [Brazilian E-Commerce Public Dataset by Olist](https://www.kaggle.com/datasets/olistbr/brazilian-ecommerce), licensed under [CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/). This is a non-commercial portfolio project. The raw data is not redistributed in this repository.
