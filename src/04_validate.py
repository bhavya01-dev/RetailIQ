"""
04_validate.py: check that the cleaned data in data/processed can be trusted.

Each check prints PASS or FAIL. The script exits with code 1 if any check fails,
so it can be used in automation later.

Run from the project root:
    python src/04_validate.py                           # checks on the processed CSVs only
    python src/04_validate.py --mysql                   # + checks that MySQL matches the CSVs
    python src/04_validate.py --mysql --rerun-loader    # + reload MySQL and prove nothing changes
    python src/04_validate.py --views                   # + check the reporting views (sql/07)

The MySQL checks read the CSVs as plain text and do not reuse the loader's code,
so a bug in the loader cannot hide itself by being repeated on both sides.
"""

import argparse
import subprocess
import sys
from datetime import date, datetime
from decimal import Decimal
from pathlib import Path

import pandas as pd

PROJECT_ROOT = Path(__file__).resolve().parent.parent
RAW_DIR = PROJECT_ROOT / "data" / "raw"
PROCESSED_DIR = PROJECT_ROOT / "data" / "processed"

# Zip prefixes must be read as text, otherwise leading zeros are lost on reading
ZIP_COLUMNS = {"customer_zip_code_prefix": str, "seller_zip_code_prefix": str}

# Primary key of each processed table (the grain, see docs/dataset.md)
PRIMARY_KEYS = {
    "orders": ["order_id"],
    "order_items": ["order_id", "order_item_id"],
    "order_payments": ["order_id", "payment_sequential"],
    "order_reviews": ["review_id", "order_id"],
    "customers": ["customer_id"],
    "products": ["product_id"],
    "sellers": ["seller_id"],
}

# (child table, child column, parent table, parent column)
FOREIGN_KEYS = [
    ("order_items", "order_id", "orders", "order_id"),
    ("order_items", "product_id", "products", "product_id"),
    ("order_items", "seller_id", "sellers", "seller_id"),
    ("orders", "customer_id", "customers", "customer_id"),
    ("order_payments", "order_id", "orders", "order_id"),
    ("order_reviews", "order_id", "orders", "order_id"),
]

results = []


def check(name, expected, actual, passed):
    """Record one check result."""
    results.append({"check": name, "expected": expected, "actual": actual,
                    "result": "PASS" if passed else "FAIL"})


def load_processed():
    return {name: pd.read_csv(PROCESSED_DIR / f"{name}.csv", dtype=ZIP_COLUMNS) for name in PRIMARY_KEYS}


def check_primary_keys(tables):
    for name, key in PRIMARY_KEYS.items():
        dups = int(tables[name].duplicated(subset=key).sum())
        check(f"no duplicate PK: {name} ({' + '.join(key)})", 0, dups, dups == 0)


def check_foreign_keys(tables):
    for child, col, parent, parent_col in FOREIGN_KEYS:
        orphans = int((~tables[child][col].isin(tables[parent][parent_col])).sum())
        check(f"no orphans: {child}.{col} -> {parent}", 0, orphans, orphans == 0)


def check_row_counts_match_log(tables):
    """Rows in each processed file must equal what the quality log says was saved."""
    qlog = pd.read_csv(PROCESSED_DIR / "etl_quality_log.csv")
    saved = qlog[qlog["step"] == "save processed file"].set_index("file")["rows_after"]
    for name, df in tables.items():
        check(f"row count matches log: {name}", int(saved[name]), len(df), int(saved[name]) == len(df))
    dropped = int(qlog["rows_dropped"].sum())
    check("rows dropped in log", 0, dropped, dropped == 0)


def check_totals_unchanged(tables):
    """Money totals must be identical before and after cleaning (no rule drops rows)."""
    raw_items = pd.read_csv(RAW_DIR / "olist_order_items_dataset.csv")
    raw_pay = pd.read_csv(RAW_DIR / "olist_order_payments_dataset.csv")
    pairs = [
        ("total product sales (price)", raw_items["price"].sum(), tables["order_items"]["price"].sum()),
        ("total freight", raw_items["freight_value"].sum(), tables["order_items"]["freight_value"].sum()),
        ("total payment_value", raw_pay["payment_value"].sum(), tables["order_payments"]["payment_value"].sum()),
    ]
    for name, raw_total, clean_total in pairs:
        # compare at cent level so tiny floating-point noise does not cause a false FAIL
        check(f"{name}: raw = processed", f"{raw_total:,.2f}", f"{clean_total:,.2f}",
              round(raw_total, 2) == round(clean_total, 2))


def check_cleaning_rules(tables):
    """Spot-check that the approved rules were applied."""
    orders, products, reviews = tables["orders"], tables["products"], tables["order_reviews"]

    # Architecture section 11 (reworded at Checkpoint 1)
    delivered = orders[orders["order_status"] == "delivered"]
    bad = int((delivered["order_delivered_customer_date"].isna() & ~delivered["is_delivered_without_date"]).sum())
    check("delivered orders have a date or are flagged", 0, bad, bad == 0)

    for col, table in [("customer_zip_code_prefix", "customers"), ("seller_zip_code_prefix", "sellers")]:
        bad = int((~tables[table][col].str.fullmatch(r"\d{5}")).sum())
        check(f"{col} is 5-digit text (leading zeros kept)", 0, bad, bad == 0)

    missing = int(products["product_category_name"].isna().sum() + products["product_category_name_english"].isna().sum())
    check("every product has a category and English name", 0, missing, missing == 0)

    leftover = [c for c in ["review_comment_title", "review_comment_message"] if c in reviews.columns]
    leftover += [c for c in products.columns if "lenght" in c]
    check("comment columns dropped, typo columns renamed", "none", leftover or "none", not leftover)


# ---------------------------------------------------------------------------
# MySQL checks (only with --mysql)
# ---------------------------------------------------------------------------
# processed CSV name -> MySQL table
CSV_TO_TABLE = {
    "customers": "dim_customer",
    "products": "dim_product",
    "sellers": "dim_seller",
    "orders": "fact_order",
    "order_items": "fact_order_item",
    "order_payments": "fact_payment",
    "order_reviews": "fact_review",
    "etl_quality_log": "etl_quality_log",
}
ALL_TABLES = ["dim_date"] + list(CSV_TO_TABLE.values())
LOG_RENAMES = {"file": "file_name", "step": "step_name"}

# (child table, child column, parent table, parent column), checked with LEFT JOINs
MYSQL_FOREIGN_KEYS = [
    ("fact_order", "customer_id", "dim_customer", "customer_id"),
    ("fact_order", "order_purchase_date", "dim_date", "date_key"),
    ("fact_order_item", "order_id", "fact_order", "order_id"),
    ("fact_order_item", "product_id", "dim_product", "product_id"),
    ("fact_order_item", "seller_id", "dim_seller", "seller_id"),
    ("fact_payment", "order_id", "fact_order", "order_id"),
    ("fact_review", "order_id", "fact_order", "order_id"),
]

details = []   # extra lines printed under the results table when something differs


def scalar(conn, sql, params=None):
    return conn.exec_driver_sql(sql, params).scalar() if params else conn.exec_driver_sql(sql).scalar()


def load_csv_text():
    """Read every processed CSV as plain text. Empty cells become NaN."""
    csv = {name: pd.read_csv(PROCESSED_DIR / f"{name}.csv", dtype=str) for name in CSV_TO_TABLE}
    csv["etl_quality_log"] = csv["etl_quality_log"].rename(columns=LOG_RENAMES)
    return csv


def decimal_sum(series):
    """Exact sum of money written as text, e.g. '0.85' -> Decimal('0.85')."""
    return sum((Decimal(v) for v in series), Decimal("0"))


def same_value(mysql_value, csv_text):
    """Compare one MySQL value with the text written in the CSV."""
    if pd.isna(csv_text):
        return mysql_value is None
    if mysql_value is None:
        return False
    if isinstance(mysql_value, Decimal):
        return mysql_value == Decimal(csv_text)
    if isinstance(mysql_value, datetime):          # check datetime before date: datetime is a kind of date
        return mysql_value.strftime("%Y-%m-%d %H:%M:%S") == csv_text
    if isinstance(mysql_value, date):
        return mysql_value.isoformat() == csv_text
    if csv_text in ("True", "False"):
        return mysql_value == (1 if csv_text == "True" else 0)
    return str(mysql_value) == csv_text


def check_mysql_row_counts(conn, csv):
    for name, table in CSV_TO_TABLE.items():
        actual = scalar(conn, f"SELECT COUNT(*) FROM {table}")
        check(f"mysql row count: {table} = {name}.csv", len(csv[name]), actual, actual == len(csv[name]))
    # dim_date: whole years from the first to the last purchase year (decided at Checkpoint A)
    years = pd.to_datetime(csv["orders"]["order_purchase_timestamp"]).dt.year
    expected = (date(years.max(), 12, 31) - date(years.min(), 1, 1)).days + 1
    actual = scalar(conn, "SELECT COUNT(*) FROM dim_date")
    check(f"mysql row count: dim_date = days {years.min()}-{years.max()}", expected, actual, actual == expected)


def check_mysql_money(conn, csv):
    for table, col, csv_name in [("fact_order_item", "price", "order_items"),
                                 ("fact_order_item", "freight_value", "order_items"),
                                 ("fact_payment", "payment_value", "order_payments")]:
        expected = decimal_sum(csv[csv_name][col])
        actual = scalar(conn, f"SELECT SUM({col}) FROM {table}")
        check(f"mysql SUM({col}) = CSV, exact decimal", f"{expected:,.2f}", f"{actual:,.2f}", actual == expected)


def check_mysql_customers(conn, csv):
    expected = csv["customers"]["customer_unique_id"].nunique()
    actual = scalar(conn, "SELECT COUNT(DISTINCT customer_unique_id) FROM dim_customer")
    check("mysql COUNT(DISTINCT customer_unique_id) = pandas", expected, actual, actual == expected)


def check_mysql_nulls(conn, csv):
    """For every CSV column, the number of NULLs in MySQL equals the number of empty cells in the CSV."""
    for name, table in CSV_TO_TABLE.items():
        cols = list(csv[name].columns)
        sql = "SELECT " + ", ".join(f"SUM({c} IS NULL)" for c in cols) + f" FROM {table}"
        mysql_nulls = [int(v) for v in conn.exec_driver_sql(sql).one()]
        csv_nulls = [int(csv[name][c].isna().sum()) for c in cols]
        differ = [f"{c}: csv {a} vs mysql {b}" for c, a, b in zip(cols, csv_nulls, mysql_nulls) if a != b]
        details.extend(f"null mismatch in {table}.{d}" for d in differ)
        check(f"mysql null counts match: {table} ({len(cols)} cols)", sum(csv_nulls), sum(mysql_nulls), not differ)


def check_mysql_orphans(conn):
    for child, col, parent, parent_col in MYSQL_FOREIGN_KEYS:
        orphans = scalar(conn, f"""
            SELECT COUNT(*) FROM {child} c
            LEFT JOIN {parent} p ON p.{parent_col} = c.{col}
            WHERE p.{parent_col} IS NULL""")
        check(f"mysql no orphans (LEFT JOIN): {child}.{col} -> {parent}", 0, orphans, orphans == 0)


def check_mysql_dates(conn, csv):
    purchases = csv["orders"]["order_purchase_timestamp"]       # ISO text sorts like dates
    for func, expected in [("MIN", purchases.min()), ("MAX", purchases.max())]:
        actual = scalar(conn, f"SELECT {func}(order_purchase_timestamp) FROM fact_order").strftime("%Y-%m-%d %H:%M:%S")
        check(f"mysql {func}(order_purchase_timestamp) = CSV", expected, actual, actual == expected)

    missing = scalar(conn, """
        SELECT COUNT(*) FROM fact_order o
        LEFT JOIN dim_date d ON d.date_key = DATE(o.order_purchase_timestamp)
        WHERE d.date_key IS NULL""")
    check("mysql every order date exists in dim_date", 0, missing, missing == 0)

    wrong = scalar(conn, "SELECT COUNT(*) FROM fact_order WHERE order_purchase_date <> DATE(order_purchase_timestamp)")
    check("mysql generated order_purchase_date = DATE(timestamp)", 0, wrong, wrong == 0)


def check_mysql_status_counts(conn, csv):
    expected = csv["orders"]["order_status"].value_counts().to_dict()
    actual = {s: n for s, n in conn.exec_driver_sql("SELECT order_status, COUNT(*) FROM fact_order GROUP BY order_status")}
    differ = [f"{s}: csv {expected.get(s, 0)} vs mysql {actual.get(s, 0)}"
              for s in sorted(set(expected) | set(actual)) if expected.get(s, 0) != actual.get(s, 0)]
    details.extend(f"status mismatch {d}" for d in differ)
    check("mysql orders by status = CSV", f"{len(expected)} statuses", f"{len(differ)} differ", not differ)


def check_mysql_spot_orders(conn, csv, n=10):
    """Pick 10 random orders and compare every field of the order, its items, payments and reviews."""
    order_ids = csv["orders"]["order_id"].sample(n).tolist()
    placeholders = ", ".join(["%s"] * n)
    specs = [("orders", "fact_order", ["order_id"]),
             ("order_items", "fact_order_item", ["order_id", "order_item_id"]),
             ("order_payments", "fact_payment", ["order_id", "payment_sequential"]),
             ("order_reviews", "fact_review", ["review_id", "order_id"])]
    fields, problems = 0, []
    for csv_name, table, key in specs:
        expected_rows = csv[csv_name][csv[csv_name]["order_id"].isin(order_ids)]
        cols = list(expected_rows.columns)
        result = conn.exec_driver_sql(f"SELECT {', '.join(cols)} FROM {table} WHERE order_id IN ({placeholders})",
                                      tuple(order_ids))
        mysql_rows = {tuple(str(r[k]) for k in key): r for r in result.mappings()}
        if len(mysql_rows) != len(expected_rows):
            problems.append(f"{table}: {len(expected_rows)} CSV rows vs {len(mysql_rows)} MySQL rows")
        for _, row in expected_rows.iterrows():
            row_key = tuple(row[k] for k in key)
            mysql_row = mysql_rows.get(row_key)
            if mysql_row is None:
                problems.append(f"{table} {row_key}: missing in MySQL")
                continue
            for c in cols:
                fields += 1
                if not same_value(mysql_row[c], row[c]):
                    problems.append(f"{table} {row_key} {c}: csv {row[c]!r} vs mysql {mysql_row[c]!r}")
    details.extend(f"spot check: {p}" for p in problems)
    check(f"mysql spot check: {n} random orders + items/payments/reviews", "0 mismatches",
          f"{len(problems)} mismatches in {fields} fields", not problems)


def fingerprint(engine):
    """Row count and CHECKSUM of every table, plus money totals. A fresh connection sees the latest commit."""
    fp = {}
    with engine.connect() as conn:
        for t in ALL_TABLES:
            fp[t] = (scalar(conn, f"SELECT COUNT(*) FROM {t}"), conn.exec_driver_sql(f"CHECKSUM TABLE {t}").one()[1])
        fp["money totals"] = tuple(scalar(conn, sql) for sql in [
            "SELECT SUM(price) FROM fact_order_item",
            "SELECT SUM(freight_value) FROM fact_order_item",
            "SELECT SUM(payment_value) FROM fact_payment"])
    return fp


def check_rerun_loader(engine):
    """Run the loader again and prove every table is identical afterwards (no duplicates, no drift)."""
    before = fingerprint(engine)
    print("Re-running the loader (src/02_load_mysql.py) ...")
    run = subprocess.run([sys.executable, str(PROJECT_ROOT / "src" / "02_load_mysql.py")],
                         capture_output=True, text=True)
    if run.returncode != 0:
        details.append("loader re-run failed:\n" + run.stderr[-2000:])
        check("rerun loader: finished without error", 0, run.returncode, False)
        return
    after = fingerprint(engine)
    for t in ALL_TABLES:
        check(f"rerun loader: {t} rows + checksum identical", before[t][0], after[t][0], before[t] == after[t])
    b, a = before["money totals"], after["money totals"]
    check("rerun loader: price, freight, payment totals identical", f"{b[0]:,.2f}", f"{a[0]:,.2f}", b == a)


def run_mysql_checks(rerun):
    from db import get_engine     # imported here so CSV-only validation needs no .env
    engine = get_engine()
    csv = load_csv_text()
    with engine.connect() as conn:
        check_mysql_row_counts(conn, csv)
        check_mysql_money(conn, csv)
        check_mysql_customers(conn, csv)
        check_mysql_nulls(conn, csv)
        check_mysql_orphans(conn)
        check_mysql_dates(conn, csv)
        check_mysql_status_counts(conn, csv)
        check_mysql_spot_orders(conn, csv)
    if rerun:
        check_rerun_loader(engine)


# ---------------------------------------------------------------------------
# Reporting-view checks (--views)
# The expected numbers below are computed from the BASE tables with the
# metric rules written out again on purpose, so a mistake in a view cannot
# hide itself by being repeated on both sides.
# ---------------------------------------------------------------------------

BASE_COUNTED = "o.order_status NOT IN ('canceled', 'unavailable') AND o.has_no_items = 0"
BASE_DELIVERED = "o.order_status = 'delivered' AND o.order_delivered_customer_date IS NOT NULL"
BASE_MONTH = "LEFT(o.order_purchase_timestamp, 7)"   # 'YYYY-MM' text, no % characters

# view -> (key columns that define its grain, SQL giving the expected row count from base tables)
VIEW_GRAIN = {
    "vw_month": (["month"],
        "SELECT PERIOD_DIFF(EXTRACT(YEAR_MONTH FROM MAX(order_purchase_date)), "
        "EXTRACT(YEAR_MONTH FROM MIN(order_purchase_date))) + 1 FROM fact_order"),
    "vw_brazil_state": (["state_code"], "SELECT 27"),
    "vw_order": (["order_id"], "SELECT COUNT(*) FROM fact_order"),
    "vw_order_item": (["order_id", "order_item_id"], "SELECT COUNT(*) FROM fact_order_item"),
    "vw_delivered_orders": (["order_id"], f"SELECT COUNT(*) FROM fact_order o WHERE {BASE_DELIVERED}"),
    "vw_monthly_sales": (["month"],
        "SELECT PERIOD_DIFF(EXTRACT(YEAR_MONTH FROM MAX(order_purchase_date)), "
        "EXTRACT(YEAR_MONTH FROM MIN(order_purchase_date))) + 1 FROM fact_order"),
    "vw_monthly_order_status": (["month", "order_status"],
        f"SELECT COUNT(DISTINCT {BASE_MONTH}, o.order_status) FROM fact_order o"),
    "vw_state_monthly_sales": (["customer_state", "month"],
        f"SELECT COUNT(DISTINCT c.customer_state, {BASE_MONTH}) FROM fact_order o "
        f"JOIN dim_customer c ON c.customer_id = o.customer_id WHERE {BASE_COUNTED}"),
    "vw_category_monthly": (["product_category", "month"],
        f"SELECT COUNT(DISTINCT p.product_category_name_english, {BASE_MONTH}) FROM fact_order_item i "
        f"JOIN fact_order o ON o.order_id = i.order_id JOIN dim_product p ON p.product_id = i.product_id "
        f"WHERE {BASE_COUNTED}"),
    "vw_product_summary": (["product_id"],
        f"SELECT COUNT(DISTINCT i.product_id) FROM fact_order_item i "
        f"JOIN fact_order o ON o.order_id = i.order_id WHERE {BASE_COUNTED}"),
    "vw_customer_summary": (["customer_unique_id"],
        f"SELECT COUNT(DISTINCT c.customer_unique_id) FROM fact_order o "
        f"JOIN dim_customer c ON c.customer_id = o.customer_id WHERE {BASE_COUNTED}"),
    "vw_customer_cohorts": (["cohort_month", "months_since_first_order"], None),   # computed in pandas
    "vw_seller_summary": (["seller_id"],
        f"SELECT COUNT(DISTINCT i.seller_id) FROM fact_order_item i "
        f"JOIN fact_order o ON o.order_id = i.order_id WHERE {BASE_COUNTED}"),
}

# view -> SQL for the product-sales total it carries (counted orders only)
VIEW_SALES_TOTALS = {
    "vw_order": "SELECT SUM(product_sales) FROM vw_order WHERE is_counted_order = 1",
    "vw_monthly_sales": "SELECT SUM(product_sales) FROM vw_monthly_sales",
    "vw_state_monthly_sales": "SELECT SUM(product_sales) FROM vw_state_monthly_sales",
    "vw_category_monthly": "SELECT SUM(product_sales) FROM vw_category_monthly",
    "vw_product_summary": "SELECT SUM(product_sales) FROM vw_product_summary",
    "vw_customer_summary": "SELECT SUM(product_sales) FROM vw_customer_summary",
    "vw_seller_summary": "SELECT SUM(product_sales) FROM vw_seller_summary",
}


def expected_cohort_rows(engine):
    """Number of (cohort month, months since first order) pairs, computed in pandas from base tables."""
    people = pd.read_sql(
        f"SELECT c.customer_unique_id AS person, {BASE_MONTH} AS ym FROM fact_order o "
        f"JOIN dim_customer c ON c.customer_id = o.customer_id WHERE {BASE_COUNTED}", engine)
    months = pd.PeriodIndex(people["ym"], freq="M")
    people["month_number"] = months.year * 12 + months.month
    people["cohort_number"] = people.groupby("person")["month_number"].transform("min")
    pairs = people.assign(offset=people["month_number"] - people["cohort_number"])[["cohort_number", "offset"]]
    return len(pairs.drop_duplicates())


def run_view_checks():
    import time
    from db import get_engine
    engine = get_engine()
    with engine.connect() as conn:
        for view, (keys, expected_sql) in VIEW_GRAIN.items():
            started = time.perf_counter()
            actual = scalar(conn, f"SELECT COUNT(*) FROM {view}")
            seconds = time.perf_counter() - started
            expected = scalar(conn, expected_sql) if expected_sql else expected_cohort_rows(engine)
            check(f"view {view}: rows = grain count ({seconds:.2f}s)", f"{expected:,}", f"{actual:,}",
                  actual == expected)
            key_list = ", ".join(keys)
            dupes = scalar(conn, f"SELECT COUNT(*) FROM (SELECT {key_list} FROM {view} "
                                 f"GROUP BY {key_list} HAVING COUNT(*) > 1) d")
            check(f"view {view}: no duplicate ({key_list})", 0, dupes, dupes == 0)

        # Exact product-sales total for counted orders, from base tables
        base_sales = scalar(conn, f"SELECT SUM(i.price) FROM fact_order_item i "
                                  f"JOIN fact_order o ON o.order_id = i.order_id WHERE {BASE_COUNTED}")
        for view, sql in VIEW_SALES_TOTALS.items():
            total = scalar(conn, sql)
            check(f"view {view}: product sales = base total", f"{base_sales:,.2f}", f"{total:,.2f}",
                  total == base_sales)

        # Payments are carried on vw_order for every order
        base_pay = scalar(conn, "SELECT SUM(payment_value) FROM fact_payment")
        view_pay = scalar(conn, "SELECT SUM(payment_total) FROM vw_order")
        check("view vw_order: payment total = base total", f"{base_pay:,.2f}", f"{view_pay:,.2f}",
              base_pay == view_pay)

        # Order counts by rule
        for flag, rule in [("is_counted_order", BASE_COUNTED), ("is_delivery_eligible", BASE_DELIVERED)]:
            expected = scalar(conn, f"SELECT COUNT(*) FROM fact_order o WHERE {rule}")
            actual = scalar(conn, f"SELECT SUM({flag}) FROM vw_order")
            check(f"view vw_order: SUM({flag}) = base rule", f"{expected:,}", f"{actual:,}", expected == actual)

        # Status chart covers every order
        status_total = scalar(conn, "SELECT SUM(orders) FROM vw_monthly_order_status")
        check("view vw_monthly_order_status: orders sum to all orders", "99,441", f"{status_total:,}",
              status_total == scalar(conn, "SELECT COUNT(*) FROM fact_order"))

        # Delivery and review metrics exist only on eligible orders
        leaks = scalar(conn, "SELECT COUNT(*) FROM vw_order WHERE is_delivery_eligible = 0 AND "
                             "(delay_days IS NOT NULL OR avg_review_score IS NOT NULL OR is_late IS NOT NULL)")
        check("view vw_order: no delivery/review metric on non-eligible orders", 0, leaks, leaks == 0)

        # Every delivered order with a review has a review score
        missing = scalar(conn, "SELECT COUNT(*) FROM vw_delivered_orders "
                               "WHERE review_count > 0 AND avg_review_score IS NULL")
        check("view vw_delivered_orders: score present when a review exists", 0, missing, missing == 0)

        # Every customer and seller state has a readable name
        unnamed = scalar(conn, "SELECT (SELECT COUNT(*) FROM vw_customer_summary WHERE state_name IS NULL) + "
                               "(SELECT COUNT(*) FROM vw_seller_summary WHERE state_name IS NULL)")
        check("view state names: every customer and seller state is named", 0, unnamed, unnamed == 0)


def main():
    parser = argparse.ArgumentParser(description="Validate the processed CSVs and, optionally, the MySQL load.")
    parser.add_argument("--mysql", action="store_true", help="also check that MySQL matches the processed CSVs")
    parser.add_argument("--rerun-loader", action="store_true",
                        help="also reload MySQL a second time and prove counts, checksums and totals do not change")
    parser.add_argument("--views", action="store_true",
                        help="also check the reporting views (grain, duplicate keys, totals against base tables)")
    args = parser.parse_args()

    tables = load_processed()
    check_primary_keys(tables)
    check_foreign_keys(tables)
    check_row_counts_match_log(tables)
    check_totals_unchanged(tables)
    check_cleaning_rules(tables)
    if args.mysql or args.rerun_loader:
        run_mysql_checks(rerun=args.rerun_loader)
    if args.views:
        run_view_checks()

    report = pd.DataFrame(results)
    with pd.option_context("display.max_colwidth", 70, "display.width", 160):
        print(report.to_string(index=False))
    for line in details:
        print("  ", line)
    failed = int((report["result"] == "FAIL").sum())
    print(f"\n{len(report) - failed} passed, {failed} failed")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
