"""
test_exports.py: prove that the dashboard exports in data/dashboard_exports/ are correct.

Run from the project root, after src/03_export_csv.py:
    python -m pytest tests/ -v

Independence: every expected number comes either from the MySQL BASE tables
(with the metric rules written out again here) or from data/processed/*.csv
read with pandas. Nothing is taken from the reporting views or the exports
under test. Money is compared as exact Decimal, never as float.
"""

import sys
from decimal import Decimal
from pathlib import Path

import pandas as pd
import pytest

PROJECT_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(PROJECT_ROOT / "src"))
from db import get_engine  # noqa: E402  (needs src/ on the path first)

EXPORT_DIR = PROJECT_ROOT / "data" / "dashboard_exports"
PROCESSED_DIR = PROJECT_ROOT / "data" / "processed"

# Metric rules (architecture section 8), written out again on purpose
COUNTED = "o.order_status NOT IN ('canceled', 'unavailable') AND o.has_no_items = 0"
DELIVERED = "o.order_status = 'delivered' AND o.order_delivered_customer_date IS NOT NULL"

# export -> key columns that define its grain (docs/tableau_handoff.md)
GRAIN = {
    "exec_monthly_sales.csv": ["month"],
    "order_status_summary.csv": ["month", "order_status"],
    "sales_by_state.csv": ["customer_state", "month"],
    "category_monthly.csv": ["product_category", "month"],
    "top_products.csv": ["product_id"],
    "customer_summary.csv": ["customer_unique_id"],
    "customer_cohorts.csv": ["cohort_month", "months_since_first_order"],
    "seller_summary.csv": ["seller_id"],
    "order_delivery_review.csv": ["order_id"],
}

# Columns that may legitimately be empty, and why
ALLOWED_EMPTY = {
    "exec_monthly_sales.csv": {"aov"},                       # months with 0 orders have no AOV
    "seller_summary.csv": {"late_rate", "on_time_rate",      # sellers with no delivered order yet
                           "avg_delay_days", "avg_review_score"},
    "order_delivery_review.csv": {"avg_review_score"},       # delivered orders without a review
}

SALES_EXPORTS = ["exec_monthly_sales.csv", "category_monthly.csv", "sales_by_state.csv", "seller_summary.csv"]


def dec_sum(series):
    """Exact sum of a text column of money values."""
    return sum((Decimal(v) for v in series if v != ""), Decimal("0"))


@pytest.fixture(scope="module")
def exports():
    """Every export, read as plain text (empty cell -> '')."""
    missing = [f for f in GRAIN if not (EXPORT_DIR / f).exists()]
    if missing:
        pytest.fail(f"exports missing, run python src/03_export_csv.py first: {missing}")
    return {f: pd.read_csv(EXPORT_DIR / f, dtype=str, keep_default_na=False, encoding="utf-8") for f in GRAIN}


@pytest.fixture(scope="module")
def mysql():
    engine = get_engine()
    with engine.connect() as conn:
        def scalar(sql):
            return conn.exec_driver_sql(sql, execution_options={"no_parameters": True}).scalar()

        def frame(sql):
            result = conn.exec_driver_sql(sql, execution_options={"no_parameters": True})
            return pd.DataFrame(result.fetchall(), columns=list(result.keys()))
        yield scalar, frame


@pytest.fixture(scope="module")
def base_counted_sales(mysql):
    scalar, _ = mysql
    return scalar(f"SELECT SUM(i.price) FROM fact_order_item i "
                  f"JOIN fact_order o ON o.order_id = i.order_id WHERE {COUNTED}")


# 1. No duplicated keys at the stated grain ---------------------------------
@pytest.mark.parametrize("file_name", list(GRAIN))
def test_no_duplicate_keys(exports, file_name):
    df = exports[file_name]
    dupes = df.duplicated(subset=GRAIN[file_name], keep=False).sum()
    assert dupes == 0, f"{file_name}: {dupes} rows share a key {GRAIN[file_name]}"


# 2. Product sales in four exports equal the MySQL total for counted orders --
@pytest.mark.parametrize("file_name", SALES_EXPORTS)
def test_product_sales_total_matches_mysql(exports, base_counted_sales, file_name):
    total = dec_sum(exports[file_name]["product_sales"])
    assert total == base_counted_sales, f"{file_name}: {total} != MySQL {base_counted_sales}"


# 3. customer_summary: total spend and one row per real person ---------------
def test_customer_summary_spend_matches_mysql(exports, base_counted_sales):
    assert dec_sum(exports["customer_summary.csv"]["product_sales"]) == base_counted_sales


def test_customer_summary_one_row_per_person(exports, mysql):
    scalar, _ = mysql
    people = scalar(f"SELECT COUNT(DISTINCT c.customer_unique_id) FROM fact_order o "
                    f"JOIN dim_customer c ON c.customer_id = o.customer_id WHERE {COUNTED}")
    assert len(exports["customer_summary.csv"]) == people


# 4. order_delivery_review: exactly the delivered orders with a date ---------
def test_delivery_export_has_exactly_the_delivered_orders(exports, mysql):
    _, frame = mysql
    expected = set(frame(f"SELECT o.order_id FROM fact_order o WHERE {DELIVERED}")["order_id"])
    exported = exports["order_delivery_review.csv"]["order_id"]
    assert len(exported) == len(expected), "row count differs from delivered orders with a date"
    assert set(exported) == expected, "order IDs differ from delivered orders with a date"


def test_delivery_export_has_score_where_review_exists(exports, mysql):
    _, frame = mysql
    reviewed = set(frame("SELECT DISTINCT order_id FROM fact_review")["order_id"])
    df = exports["order_delivery_review.csv"]
    has_review = df["order_id"].isin(reviewed)
    assert (df.loc[has_review, "avg_review_score"] != "").all(), "a reviewed order has no score"
    assert (df.loc[~has_review, "avg_review_score"] == "").all(), "an order without a review has a score"


def test_delivery_export_review_score_is_per_order_average(exports, mysql):
    _, frame = mysql
    base = frame("SELECT order_id, AVG(review_score) AS score FROM fact_review GROUP BY order_id")
    df = exports["order_delivery_review.csv"]
    merged = df[df["avg_review_score"] != ""].merge(base, on="order_id")
    differ = (merged["avg_review_score"].map(Decimal) != merged["score"].map(Decimal)).sum()
    assert differ == 0, f"{differ} orders have a review score that is not the per-order average"


# 5. order_status_summary adds up to every order ------------------------------
def test_status_summary_sums_to_all_orders(exports, mysql):
    scalar, frame = mysql
    df = exports["order_status_summary.csv"]
    assert df["orders"].astype(int).sum() == scalar("SELECT COUNT(*) FROM fact_order")
    base = frame("SELECT LEFT(order_purchase_timestamp, 7) AS ym, COUNT(*) AS orders "
                 "FROM fact_order GROUP BY ym").set_index("ym")["orders"]
    per_month = df.assign(ym=df["month"].str[:7]).groupby("ym")["orders"].apply(lambda s: s.astype(int).sum())
    assert per_month.sort_index().to_dict() == base.sort_index().astype(int).to_dict()


# 6. Headline KPIs recomputed in pandas from data/processed/*.csv -------------
@pytest.fixture(scope="module")
def pandas_kpis():
    orders = pd.read_csv(PROCESSED_DIR / "orders.csv", dtype=str)
    items = pd.read_csv(PROCESSED_DIR / "order_items.csv", dtype=str)
    customers = pd.read_csv(PROCESSED_DIR / "customers.csv", dtype=str)
    counted = orders[~orders["order_status"].isin(["canceled", "unavailable"])
                     & (orders["has_no_items"] == "False")]
    counted = counted.merge(customers[["customer_id", "customer_unique_id"]], on="customer_id")
    sales = dec_sum(items.loc[items["order_id"].isin(counted["order_id"]), "price"])
    per_person = counted.groupby("customer_unique_id").size()
    return {"product_sales": sales, "orders": len(counted), "customers": len(per_person),
            "repeat_customers": int((per_person >= 2).sum())}


def test_kpi_product_sales(exports, pandas_kpis):
    assert dec_sum(exports["exec_monthly_sales.csv"]["product_sales"]) == pandas_kpis["product_sales"]


def test_kpi_orders(exports, pandas_kpis):
    assert exports["exec_monthly_sales.csv"]["orders"].astype(int).sum() == pandas_kpis["orders"]


def test_kpi_unique_customers(exports, pandas_kpis):
    assert len(exports["customer_summary.csv"]) == pandas_kpis["customers"]


def test_kpi_repeat_rate(exports, pandas_kpis):
    exported = exports["customer_summary.csv"]["is_repeat_customer"].astype(int).sum()
    assert exported == pandas_kpis["repeat_customers"]
    rate = round(100 * pandas_kpis["repeat_customers"] / pandas_kpis["customers"], 2)
    assert rate == 3.04, f"repeat rate {rate}% differs from the documented 3.04%"


# 7. No empty key columns, and no column that is entirely empty ---------------
@pytest.mark.parametrize("file_name", list(GRAIN))
def test_no_empty_cells_in_unexpected_columns(exports, file_name):
    df = exports[file_name]
    allowed = ALLOWED_EMPTY.get(file_name, set())
    empty = {col: int((df[col] == "").sum()) for col in df.columns if col not in allowed}
    bad = {col: n for col, n in empty.items() if n}
    assert not bad, f"{file_name}: unexpected empty cells {bad}"
    assert all(not df[k].eq("").any() for k in GRAIN[file_name])


@pytest.mark.parametrize("file_name", list(GRAIN))
def test_no_column_entirely_empty_and_no_unnamed_columns(exports, file_name):
    df = exports[file_name]
    assert not [c for c in df.columns if c.startswith("Unnamed") or not c.strip()]
    assert not [c for c in df.columns if (df[c] == "").all()], f"{file_name} has an all-empty column"


# Format checks the Tableau hand-off relies on --------------------------------
@pytest.mark.parametrize("file_name", list(GRAIN))
def test_dates_are_iso_and_month_is_first_of_month(exports, file_name):
    df = exports[file_name]
    for col in [c for c in df.columns if c in ("month", "cohort_month") or c.endswith("_date")]:
        values = df.loc[df[col] != "", col]
        assert values.str.fullmatch(r"\d{4}-\d{2}-\d{2}").all(), f"{file_name}.{col} is not YYYY-MM-DD"
        if col in ("month", "cohort_month"):
            assert values.str.endswith("-01").all(), f"{file_name}.{col} is not the first day of a month"
