"""
03_export_csv.py: export the reporting views to CSV files for Tableau Public.

Run from the project root, after the data is loaded and the views exist:
    python src/db.py sql/07_reporting_views.sql
    python src/03_export_csv.py

One export file per view, written to data/dashboard_exports/ (see docs/tableau_handoff.md).
- Every metric rule lives in the views (sql/07_reporting_views.sql). This script
  only SELECTs named columns, plus readable label columns for 0/1 flags.
- UTF-8, header row, no index column, no unnamed columns.
- Dates as YYYY-MM-DD. Flags as 0/1. NULL becomes an empty cell.
- Money and rates are written exactly as MySQL returns them (Decimal, no float rounding).
- Re-runnable: each file is written to a temporary name and then swapped in,
  so a failed run never leaves a half-written export behind.

Connection settings come from .env (see src/db.py). No credentials in this file.
"""

import csv
import logging
import sys
import time
from datetime import date, datetime
from decimal import Decimal
from pathlib import Path

from db import get_engine

PROJECT_ROOT = Path(__file__).resolve().parent.parent
EXPORT_DIR = PROJECT_ROOT / "data" / "dashboard_exports"

log = logging.getLogger("export")

# Readable labels for 0/1 flags (the flag itself is exported too)
MONTH_LABEL = ("CASE is_partial_month WHEN 1 THEN 'Partial month' "
               "ELSE 'Complete month' END AS month_status_label")

# file name -> (source view, columns in export order, ORDER BY)
EXPORTS = {
    "exec_monthly_sales.csv": ("vw_monthly_sales", [
        "month", "year_month_key", "is_partial_month", "month_status_label",
        "orders", "product_sales", "freight_value", "aov", "unique_customers", "items_sold",
    ], "month"),
    "order_status_summary.csv": ("vw_monthly_order_status", [
        "month", "is_partial_month", MONTH_LABEL,
        "order_status", "orders", "counted_orders",
    ], "month, order_status"),
    "sales_by_state.csv": ("vw_state_monthly_sales", [
        "customer_state", "state_name", "region",
        "month", "is_partial_month", MONTH_LABEL,
        "orders", "product_sales", "freight_value",
    ], "customer_state, month"),
    "category_monthly.csv": ("vw_category_monthly", [
        "product_category", "month", "is_partial_month", MONTH_LABEL,
        "product_sales", "freight_value", "items_sold", "orders",
    ], "product_category, month"),
    "top_products.csv": ("vw_product_summary", [
        "product_id", "product_category", "sales_rank",
        "product_sales", "items_sold", "orders", "avg_price", "freight_value",
    ], "sales_rank, product_id"),
    "customer_summary.csv": ("vw_customer_summary", [
        "customer_unique_id", "customer_state", "state_name", "region",
        "first_order_date", "last_order_date", "cohort_month",
        "orders", "product_sales", "freight_value", "avg_order_value", "recency_days",
        "segment", "spend_quintile", "is_high_value", "high_value_label",
        "is_repeat_customer", "repeat_label",
    ], "customer_unique_id"),
    "customer_cohorts.csv": ("vw_customer_cohorts", [
        "cohort_month", "is_partial_cohort",
        "CASE is_partial_cohort WHEN 1 THEN 'Partial month' ELSE 'Complete month' END AS cohort_status_label",
        "months_since_first_order", "cohort_size", "active_customers", "retention_rate",
    ], "cohort_month, months_since_first_order"),
    "seller_summary.csv": ("vw_seller_summary", [
        "seller_id", "seller_state", "state_name", "region",
        "product_sales", "items_sold", "orders", "delivered_orders", "late_orders",
        "late_rate", "on_time_rate", "avg_delay_days", "reviewed_orders", "avg_review_score",
        "sales_rank", "meets_min_orders",
        "CASE meets_min_orders WHEN 1 THEN '30+ delivered orders' "
        "ELSE 'Under 30 delivered orders' END AS min_orders_label",
    ], "sales_rank, seller_id"),
    "order_delivery_review.csv": ("vw_delivered_orders", [
        "order_id", "purchase_date", "month", "is_partial_month", MONTH_LABEL,
        "customer_state", "state_name", "region",
        "delivered_date", "estimated_delivery_date", "delivery_days", "delay_days",
        "delay_bucket", "is_on_time", "on_time_label",
        "review_count", "avg_review_score",
        "product_sales", "freight_value", "item_count", "seller_count",
    ], "purchase_date, order_id"),
}


def as_csv_text(value):
    """One cell as text: NULL -> empty, dates ISO, Decimal written exactly."""
    if value is None:
        return ""
    if isinstance(value, datetime):          # check before date: datetime is a kind of date
        return value.isoformat(sep=" ")
    if isinstance(value, date):
        return value.isoformat()              # YYYY-MM-DD
    if isinstance(value, Decimal):
        return format(value, "f")             # plain digits, never scientific notation
    return str(value)


def export_one(conn, file_name, view, columns, order_by):
    sql = f"SELECT {', '.join(columns)} FROM {view} ORDER BY {order_by}"
    started = time.perf_counter()
    result = conn.exec_driver_sql(sql, execution_options={"no_parameters": True})
    header = list(result.keys())
    if any(not name or name != name.lower() or " " in name for name in header) or len(set(header)) != len(header):
        sys.exit(f"ERROR: {file_name} has an empty, duplicated or non-snake_case column name: {header}")
    rows = result.fetchall()

    target = EXPORT_DIR / file_name
    temp = target.with_suffix(".csv.tmp")
    with temp.open("w", newline="", encoding="utf-8") as f:
        writer = csv.writer(f, lineterminator="\n")
        writer.writerow(header)
        writer.writerows([as_csv_text(v) for v in row] for row in rows)
    temp.replace(target)                      # swap in only after a complete write

    size_kb = target.stat().st_size / 1024
    log.info("wrote %-26s %8d rows  %3d columns  %8.1f KB  %5.1f s  (from %s)",
             file_name, len(rows), len(header), size_kb, time.perf_counter() - started, view)
    return len(rows), size_kb


def main():
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
    EXPORT_DIR.mkdir(parents=True, exist_ok=True)
    engine = get_engine()
    started = time.perf_counter()
    total_rows, total_kb = 0, 0.0
    with engine.connect() as conn:
        for file_name, (view, columns, order_by) in EXPORTS.items():
            rows, kb = export_one(conn, file_name, view, columns, order_by)
            total_rows += rows
            total_kb += kb
    log.info("Done: %d files, %d rows, %.1f MB in %.1f s -> %s", len(EXPORTS), total_rows,
             total_kb / 1024, time.perf_counter() - started, EXPORT_DIR.relative_to(PROJECT_ROOT))


if __name__ == "__main__":
    main()
