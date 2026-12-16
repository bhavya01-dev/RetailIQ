# Dashboard exports

These CSV files feed the RetailIQ Tableau Public dashboards. They are written by `python src/03_export_csv.py` from the reporting views in `sql/07_reporting_views.sql` and checked by `python -m pytest tests/`. Every column is described in [docs/tableau_handoff.md](../../docs/tableau_handoff.md).

**In this repository:** the 7 small exports (each under 5 MB). **Not committed:** `customer_summary.csv` (about 14.6 MB) and `order_delivery_review.csv` (about 16.9 MB), which are too large for the repository. Run the export script to create them. The exports are deterministic, so a re-run produces byte-identical files.

Currency is BRL. Product sales exclude freight, and they are sales, not profit.

## Data source and licence

Derived from the [Brazilian E-Commerce Public Dataset by Olist](https://www.kaggle.com/datasets/olistbr/brazilian-ecommerce), licensed under [CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/). These files are adapted data (cleaned, aggregated and labelled) and are shared under the same licence, for non-commercial use, with credit to Olist.
