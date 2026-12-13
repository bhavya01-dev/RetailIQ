"""
04_validate.py: check that the cleaned data in data/processed can be trusted.

Each check prints PASS or FAIL. The script exits with code 1 if any check fails,
so it can be used in automation later.

Run from the project root, after 01_clean.py:  python src/04_validate.py
"""

import sys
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


def main():
    tables = load_processed()
    check_primary_keys(tables)
    check_foreign_keys(tables)
    check_row_counts_match_log(tables)
    check_totals_unchanged(tables)
    check_cleaning_rules(tables)

    report = pd.DataFrame(results)
    with pd.option_context("display.max_colwidth", 60, "display.width", 150):
        print(report.to_string(index=False))
    failed = int((report["result"] == "FAIL").sum())
    print(f"\n{len(report) - failed} passed, {failed} failed")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
