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
- [ ] Phase 1: Data profiling and cleaning (in progress)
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
