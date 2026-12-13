"""
01_clean.py: clean the raw Olist CSV files.

Reads:  data/raw/*.csv          (never modified)
Writes: data/processed/*.csv    (cleaned tables, overwritten on every run)
        data/processed/etl_quality_log.csv
        reports/data_quality_report.md

Principle: flag problems with boolean columns instead of deleting rows.
Only exact duplicate rows are dropped, and every drop is counted in the log.
The rules implemented here are documented in docs/dataset.md (section 3).

Run from the project root:  python src/01_clean.py
"""

import logging
from pathlib import Path

import pandas as pd

# ---------------------------------------------------------------------------
# Paths: built from this file's location, so the script works from any folder
# ---------------------------------------------------------------------------
PROJECT_ROOT = Path(__file__).resolve().parent.parent
RAW_DIR = PROJECT_ROOT / "data" / "raw"
PROCESSED_DIR = PROJECT_ROOT / "data" / "processed"
REPORTS_DIR = PROJECT_ROOT / "reports"

RAW_FILES = {
    "orders": "olist_orders_dataset.csv",
    "order_items": "olist_order_items_dataset.csv",
    "order_payments": "olist_order_payments_dataset.csv",
    "order_reviews": "olist_order_reviews_dataset.csv",
    "customers": "olist_customers_dataset.csv",
    "products": "olist_products_dataset.csv",
    "sellers": "olist_sellers_dataset.csv",
    "category_translation": "product_category_name_translation.csv",
}
# The geolocation file is deliberately not used in the MVP (see docs/architecture.md).

# Zip code prefixes must be read as text, otherwise "01037" becomes the number 1037.
ZIP_COLUMNS = {"customer_zip_code_prefix": str, "seller_zip_code_prefix": str}

DATE_COLUMNS = {
    "orders": [
        "order_purchase_timestamp",
        "order_approved_at",
        "order_delivered_carrier_date",
        "order_delivered_customer_date",
        "order_estimated_delivery_date",
    ],
    "order_items": ["shipping_limit_date"],
    "order_reviews": ["review_creation_date", "review_answer_timestamp"],
}

# Two categories exist in products but not in the translation file.
# English names chosen by hand (approved at Checkpoint 1).
MANUAL_CATEGORY_TRANSLATIONS = {
    "portateis_cozinha_e_preparadores_de_alimentos": "portable_kitchen_and_food_preparers",
    "pc_gamer": "pc_gamer",
    "unknown": "unknown",
}

log = logging.getLogger("clean")


# ---------------------------------------------------------------------------
# Quality log: one entry per cleaning step
# ---------------------------------------------------------------------------
class QualityLog:
    """Collects one row per cleaning step: file, step, rows before/after, rows flagged."""

    def __init__(self):
        self.rows = []

    def add(self, file, step, rows_before, rows_after, rows_flagged=0, note=""):
        self.rows.append({
            "file": file,
            "step": step,
            "rows_before": rows_before,
            "rows_after": rows_after,
            "rows_dropped": rows_before - rows_after,
            "rows_flagged": int(rows_flagged),
            "note": note,
        })
        log.info("%-20s | %-38s | before %7d | after %7d | flagged %6d %s",
                 file, step, rows_before, rows_after, rows_flagged, f"| {note}" if note else "")

    def to_frame(self):
        return pd.DataFrame(self.rows)


# ---------------------------------------------------------------------------
# Generic steps used for every file
# ---------------------------------------------------------------------------
def load_raw(name, qlog):
    """Read one raw CSV. Zip columns are read as text to keep leading zeros."""
    df = pd.read_csv(RAW_DIR / RAW_FILES[name], dtype=ZIP_COLUMNS)
    qlog.add(name, "load raw file", len(df), len(df), note=f"{df.shape[1]} columns")
    return df


def drop_exact_duplicates(df, name, qlog):
    """Remove rows that are identical in every column (true duplicates only)."""
    before = len(df)
    df = df.drop_duplicates()
    qlog.add(name, "drop exact duplicate rows", before, len(df))
    return df


def parse_dates(df, name, qlog):
    """Convert date columns to datetime. Count any value that fails to parse."""
    failed = 0
    for col in DATE_COLUMNS.get(name, []):
        parsed = pd.to_datetime(df[col], errors="coerce")
        failed += int((parsed.isna() & df[col].notna()).sum())
        df[col] = parsed
    if name in DATE_COLUMNS:
        qlog.add(name, "parse date columns", len(df), len(df), rows_flagged=failed,
                 note=f"{len(DATE_COLUMNS[name])} date column(s); flagged = values that failed to parse")
    return df


def check_zip_codes(df, col, name, qlog):
    """Zip prefixes should be 5 digits stored as text. We only count bad ones, never change them."""
    bad = ~df[col].str.fullmatch(r"\d{5}")
    starts_with_zero = int(df[col].str.startswith("0").sum())
    qlog.add(name, f"check {col}", len(df), len(df), rows_flagged=bad.sum(),
             note=f"flagged = not 5 digits; {starts_with_zero} start with 0 (kept as text)")
    return df


# ---------------------------------------------------------------------------
# File-specific cleaning
# ---------------------------------------------------------------------------
def clean_orders(orders, items, payments, qlog):
    """Add flags for status/date problems and for orders missing items or payments.

    Missing delivery dates on orders that were never delivered are legitimate and left as is.
    """
    n = len(orders)
    status = orders["order_status"]
    purchase = orders["order_purchase_timestamp"]
    approved = orders["order_approved_at"]
    carrier = orders["order_delivered_carrier_date"]
    delivered_at = orders["order_delivered_customer_date"]
    estimated = orders["order_estimated_delivery_date"]

    # Delivered, but no delivery date: excluded from delivery metrics by the metric rules
    orders["is_delivered_without_date"] = status.eq("delivered") & delivered_at.isna()
    qlog.add("orders", "flag is_delivered_without_date", n, n, orders["is_delivered_without_date"].sum())

    # Canceled, yet a delivery date exists: status and dates disagree
    orders["is_canceled_with_delivery_date"] = status.eq("canceled") & delivered_at.notna()
    qlog.add("orders", "flag is_canceled_with_delivery_date", n, n, orders["is_canceled_with_delivery_date"].sum())

    # Dates in an impossible order. Comparisons with a missing date are False, so they are not flagged.
    date_rules = [
        approved < purchase,        # approved before purchase
        carrier < purchase,         # carrier pickup before purchase
        carrier < approved,         # carrier pickup before approval
        delivered_at < purchase,    # delivered before purchase
        delivered_at < carrier,     # delivered before carrier pickup
        estimated < purchase,       # estimated delivery before purchase
    ]
    orders["is_date_inconsistent"] = pd.concat(date_rules, axis=1).any(axis=1)
    qlog.add("orders", "flag is_date_inconsistent", n, n, orders["is_date_inconsistent"].sum(),
             note="kept in all metrics (Checkpoint 1)")

    # Orders with no items have no product sales; excluded from sales metrics (Checkpoint 1)
    orders["has_no_items"] = ~orders["order_id"].isin(items["order_id"])
    qlog.add("orders", "flag has_no_items", n, n, orders["has_no_items"].sum())

    orders["has_no_payment"] = ~orders["order_id"].isin(payments["order_id"])
    qlog.add("orders", "flag has_no_payment", n, n, orders["has_no_payment"].sum())

    not_delivered_no_date = (~status.eq("delivered") & delivered_at.isna()).sum()
    qlog.add("orders", "keep missing dates (not delivered)", n, n, 0,
             note=f"{not_delivered_no_date} non-delivered orders legitimately have no delivery date")
    return orders


def clean_payments(payments, qlog):
    """Flag zero-value payments and zero installments. Nothing is removed."""
    n = len(payments)
    payments["is_zero_value"] = payments["payment_value"].eq(0)
    qlog.add("order_payments", "flag is_zero_value", n, n, payments["is_zero_value"].sum())

    payments["is_zero_installments"] = payments["payment_installments"].eq(0)
    qlog.add("order_payments", "flag is_zero_installments", n, n, payments["is_zero_installments"].sum())
    return payments


def clean_reviews(reviews, qlog):
    """Drop free-text comments (out of scope) and flag review IDs reused across orders."""
    n = len(reviews)
    text_cols = ["review_comment_title", "review_comment_message"]
    reviews = reviews.drop(columns=text_cols)
    qlog.add("order_reviews", "drop free-text comment columns", n, n, 0,
             note="dropped " + ", ".join(text_cols) + " (text analysis out of scope)")

    # review_id alone is not unique; the real key is (review_id, order_id)
    reviews["is_shared_review_id"] = reviews["review_id"].duplicated(keep=False)
    qlog.add("order_reviews", "flag is_shared_review_id", n, n, reviews["is_shared_review_id"].sum(),
             note="key = review_id + order_id")
    return reviews


def clean_products(products, translation, qlog):
    """Fix column typos, fill missing categories with 'unknown', add English category names."""
    n = len(products)
    products = products.rename(columns={
        "product_name_lenght": "product_name_length",
        "product_description_lenght": "product_description_length",
    })
    qlog.add("products", "rename typo columns", n, n, 0,
             note="product_name_lenght, product_description_lenght -> ...length")

    missing_category = products["product_category_name"].isna()
    products["product_category_name"] = products["product_category_name"].fillna("unknown")
    qlog.add("products", "fill missing category with unknown", n, n, missing_category.sum())

    # Look up English names; categories not in the file fall back to the manual mapping
    lookup = dict(zip(translation["product_category_name"], translation["product_category_name_english"]))
    english = products["product_category_name"].map(lookup)
    needs_fallback = english.isna() & products["product_category_name"].ne("unknown")
    english = english.fillna(products["product_category_name"].map(MANUAL_CATEGORY_TRANSLATIONS))
    qlog.add("products", "translate categories (manual fallback)", n, n, needs_fallback.sum(),
             note="flagged = products translated by the manual fallback")

    # Last resort for any future unmatched category: keep the Portuguese name, and say so
    still_missing = english.isna()
    if still_missing.any():
        log.warning("Categories with no translation, Portuguese name kept: %s",
                    sorted(products.loc[still_missing, "product_category_name"].unique()))
    products["product_category_name_english"] = english.fillna(products["product_category_name"])
    qlog.add("products", "keep Portuguese name if untranslated", n, n, still_missing.sum())

    # Counts and measurements are whole numbers, but pandas stores them as decimals (40.0)
    # because some are missing. "Int64" is a whole-number type that still allows blanks.
    # Values are left untouched (no imputation); we only convert after checking they are whole.
    measure_cols = ["product_name_length", "product_description_length", "product_photos_qty",
                    "product_weight_g", "product_length_cm", "product_height_cm", "product_width_cm"]
    for col in measure_cols:
        values = products[col].dropna()
        if (values % 1 == 0).all():
            products[col] = products[col].astype("Int64")
        else:
            log.warning("%s has non-whole values; left as decimal", col)
    qlog.add("products", "store measurements as whole numbers", n, n, 0,
             note="missing values stay blank; 4 products with weight 0 kept as is")
    return products


# ---------------------------------------------------------------------------
# Outputs
# ---------------------------------------------------------------------------
def save_processed(tables, qlog):
    """Write every cleaned table to data/processed (overwrites old files)."""
    PROCESSED_DIR.mkdir(parents=True, exist_ok=True)
    for name, df in tables.items():
        df.to_csv(PROCESSED_DIR / f"{name}.csv", index=False)
        qlog.add(name, "save processed file", len(df), len(df), note=f"data/processed/{name}.csv")


def markdown_table(df):
    """Render a small DataFrame as a Markdown table (no extra library needed)."""
    cols = list(df.columns)
    lines = ["| " + " | ".join(cols) + " |", "| " + " | ".join("---" for _ in cols) + " |"]
    for _, row in df.iterrows():
        lines.append("| " + " | ".join(str(v) for v in row.values) + " |")
    return "\n".join(lines)


def build_report(qlog_df, tables, raw_sales):
    """Write reports/data_quality_report.md: the step log plus the checks listed in architecture section 11."""
    orders, items, reviews = tables["orders"], tables["order_items"], tables["order_reviews"]

    read = qlog_df[qlog_df["step"] == "load raw file"].set_index("file")["rows_before"]
    kept = qlog_df[qlog_df["step"] == "save processed file"].set_index("file")["rows_after"]
    rows_summary = pd.DataFrame({"rows_read": read, "rows_kept": kept}).reset_index(names="file")
    rows_summary["rows_kept"] = rows_summary["rows_kept"].map(
        lambda v: "merged into products" if pd.isna(v) else int(v))

    missing = []
    for name, df in tables.items():
        for col, count in df.isna().sum().items():
            if count:
                missing.append({"file": name, "column": col, "nulls": int(count),
                                "null_%": round(100 * count / len(df), 2)})

    missing_delivery = (orders[orders["order_delivered_customer_date"].isna()]["order_status"]
                        .value_counts().rename_axis("order_status").reset_index(name="orders_missing_delivery_date"))

    per_order = reviews.groupby("order_id").size()
    review_sharing = pd.DataFrame([
        {"check": "rows whose review_id is shared with another order", "count": int(reviews["is_shared_review_id"].sum())},
        {"check": "distinct review_ids shared across orders",
         "count": int(reviews.loc[reviews["is_shared_review_id"], "review_id"].nunique())},
        {"check": "orders with more than one review", "count": int((per_order > 1).sum())},
    ])

    orphans = pd.DataFrame([
        {"check": "order_items -> orders", "orphans": int((~items["order_id"].isin(orders["order_id"])).sum())},
        {"check": "order_items -> products", "orphans": int((~items["product_id"].isin(tables["products"]["product_id"])).sum())},
        {"check": "order_items -> sellers", "orphans": int((~items["seller_id"].isin(tables["sellers"]["seller_id"])).sum())},
        {"check": "orders -> customers", "orphans": int((~orders["customer_id"].isin(tables["customers"]["customer_id"])).sum())},
        {"check": "order_payments -> orders", "orphans": int((~tables["order_payments"]["order_id"].isin(orders["order_id"])).sum())},
        {"check": "order_reviews -> orders", "orphans": int((~reviews["order_id"].isin(orders["order_id"])).sum())},
    ])

    step_log = qlog_df[~qlog_df["step"].isin(["load raw file", "save processed file"])]

    text = f"""# Data quality report

Generated by `src/01_clean.py`. Rules and their reasons are documented in [docs/dataset.md](../docs/dataset.md).
The machine-readable version of the step log is `data/processed/etl_quality_log.csv`.

## Rows read and kept

{markdown_table(rows_summary)}

Total rows dropped: **{int(qlog_df['rows_dropped'].sum())}**. Problems are flagged with boolean columns instead of deleted.

## Product sales check

| Measure | BRL |
| --- | ---: |
| Item price total, raw | {raw_sales:,.2f} |
| Item price total, processed | {items['price'].sum():,.2f} |

## Cleaning steps

{markdown_table(step_log.drop(columns=['rows_dropped']))}

## Missing values by column (processed files)

{markdown_table(pd.DataFrame(missing))}

## Orders with a missing delivery date, by status

{markdown_table(missing_delivery)}

## Reviews that share an ID or an order

{markdown_table(review_sharing)}

## Orphan keys (processed files)

{markdown_table(orphans)}
"""
    REPORTS_DIR.mkdir(parents=True, exist_ok=True)
    (REPORTS_DIR / "data_quality_report.md").write_text(text)


# ---------------------------------------------------------------------------
# Main pipeline
# ---------------------------------------------------------------------------
def main():
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
    qlog = QualityLog()

    # 1. Load every raw file, drop true duplicates, parse dates
    raw = {}
    for name in RAW_FILES:
        df = load_raw(name, qlog)
        df = drop_exact_duplicates(df, name, qlog)
        raw[name] = parse_dates(df, name, qlog)
    raw_sales = raw["order_items"]["price"].sum()

    # 2. File-specific cleaning
    customers = check_zip_codes(raw["customers"], "customer_zip_code_prefix", "customers", qlog)
    sellers = check_zip_codes(raw["sellers"], "seller_zip_code_prefix", "sellers", qlog)
    items = raw["order_items"]  # no changes beyond duplicates and dates; freight = 0 is kept as is
    payments = clean_payments(raw["order_payments"], qlog)
    orders = clean_orders(raw["orders"], items, payments, qlog)
    reviews = clean_reviews(raw["order_reviews"], qlog)
    products = clean_products(raw["products"], raw["category_translation"], qlog)

    # 3. Save outputs. The translation file is merged into products, so it is not saved separately.
    tables = {
        "orders": orders,
        "order_items": items,
        "order_payments": payments,
        "order_reviews": reviews,
        "customers": customers,
        "products": products,
        "sellers": sellers,
    }
    save_processed(tables, qlog)

    qlog_df = qlog.to_frame()
    qlog_df.to_csv(PROCESSED_DIR / "etl_quality_log.csv", index=False)
    build_report(qlog_df, tables, raw_sales)
    log.info("Done: %d processed files, quality log and report written.", len(tables))


if __name__ == "__main__":
    main()
