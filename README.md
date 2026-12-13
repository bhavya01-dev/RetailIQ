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
- [ ] Phase 2: MySQL schema and load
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

# 4. Copy the environment template (MySQL settings are used from Phase 2)
cp .env.example .env
```

## How to run (in order)

```bash
source .venv/bin/activate

# 1. Profiling (optional, read-only): open and run notebooks/01_data_profiling.ipynb
jupyter notebook notebooks/01_data_profiling.ipynb

# 2. Clean raw CSVs -> data/processed/ (safe to re-run; raw files are never changed)
python src/01_clean.py

# 3. Validate the cleaned data (prints PASS/FAIL per check, exit code 1 on any failure)
python src/04_validate.py
```

`02_load_mysql.py` and `03_export_csv.py` are added in later phases.

## Data quality in brief

- **0 rows dropped.** No file has exact duplicate rows, so problems are **flagged** with boolean columns (for example `is_date_inconsistent`, `has_no_items`) instead of deleted.
- Product sales are **13,591,643.70 BRL** before and after cleaning, checked by `04_validate.py`.
- Payments exceed price + freight by 165,318.88 BRL. 98% of that is payments on orders that have no items, almost all of them canceled or unavailable. The full breakdown is in [docs/dataset.md](docs/dataset.md).
- `review_id` is not unique in the source data. The review key is `review_id` + `order_id`.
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
