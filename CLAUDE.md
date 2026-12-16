# CLAUDE.md: RetailIQ

## Project summary
RetailIQ is an end-to-end analytics project for a resume portfolio, built on the public Olist Brazilian E-Commerce dataset (9 CSV files, ~100k orders, 2016-2018, currency BRL). The owner is a student-level analyst: explain reasoning in plain language so every decision can be defended in an interview.

Pipeline: Olist CSVs -> Python ETL -> MySQL -> SQL analysis -> CSV exports -> Tableau Public -> insights report.
Tableau Public cannot connect to MySQL, so dashboards are built from CSV exports.

The full design is in docs/architecture.md and is the source of truth. If an instruction conflicts with it, say so and ask.
Dataset grain, profiling findings and cleaning rules are in docs/dataset.md.

## Current status
- Phase 1 (setup, profiling, cleaning, validation): done. Cleaned CSVs in data/processed/, 0 rows dropped, 29/29 validation checks pass.
- Phase 2 (MySQL schema and load): done. Design in docs/schema.md, schema in sql/01_schema.sql, loader src/02_load_mysql.py, 73/73 checks pass with `python src/04_validate.py --mysql --rerun-loader`.
- MySQL: Community Server 9.6 at /usr/local/mysql (a stopped Homebrew copy also exists, leave it alone). Project user retailiq_app, privileges on retailiq.* only. Settings in .env: never print or read its values; check presence only.
- src/db.py is the shared connection helper (get_engine) and runs .sql files: `python src/db.py sql/01_schema.sql`.
- Phase 3 (SQL analysis, reporting views, exports, export tests): done. 13 views in sql/07_reporting_views.sql (69/69 checks with `python src/04_validate.py --views`), 28 queries in sql/02-06 (results in docs/sql_catalog.md via `python src/run_queries.py --update-catalog`), index demo in sql/08 + docs/index_performance.md, 9 exports via `python src/03_export_csv.py`, 50/50 tests with `python -m pytest tests/`. Draft findings in reports/findings_draft.md (DRAFT, to verify).
- Metric rules live in ONE place: the vw_ reporting views (sql/07_reporting_views.sql). Queries and exports read the views instead of re-implementing the rules. Delivery metrics and avg_review_score are NULL in vw_order unless the order is delivery-eligible.
- Running sql/01_schema.sql drops the database, including the views: re-run sql/07 after any schema rebuild.
- data/dashboard_exports/: the 7 small exports are committed (owner's decision at Checkpoint C, attribution in data/dashboard_exports/README.md). customer_summary.csv and order_delivery_review.csv (>5 MB) are git-ignored. Never commit any other data file.
- pymysql treats % as a parameter marker when SQL is sent through pandas/SQLAlchemy driver calls: pass execution_options={"no_parameters": True} or avoid % in Python-sent SQL.
- Next: Phase 4 (Tableau Public dashboards from docs/tableau_handoff.md, insights report).

## Working rules
- Ask before making any assumption that changes the numbers. Do not guess.
- Show key findings as small tables in the terminal, not walls of text.
- Do not install anything outside the project virtual environment (.venv).
- Never put real credentials in any file.
- Keep code simple and readable over clever.
- Make small, logical git commits as you go (conventional commit messages, main branch only).
- Never modify files in data/raw/.

## GitHub safety checks before every push
1. Run git status and git diff --stat and show what is about to be pushed.
2. Confirm nothing from data/raw/ or data/processed/ is staged, and from data/dashboard_exports/ only the 7 approved small exports and their README, no .env file, and no passwords, API keys or tokens in staged content (search for "password", "secret", "token", "key").
3. Confirm no staged file is larger than 5 MB. If one is, stop and ask.
4. Only then commit and push. Never force-push or rewrite history. If a secret or data file was committed by mistake, stop and tell the owner.
