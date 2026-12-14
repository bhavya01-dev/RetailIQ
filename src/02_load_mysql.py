"""
02_load_mysql.py: load the cleaned CSVs from data/processed into MySQL.

Run from the project root, after 01_clean.py and sql/01_schema.sql:
    python src/02_load_mysql.py

How it stays safe and re-runnable:
- The whole reload is ONE transaction: delete old rows (children first), insert
  new rows (parents first), then commit. If anything fails, everything is rolled
  back and the database keeps its previous contents.
- Foreign-key checks stay ON, so a row pointing at a missing parent stops the load.
- MySQL runs in strict mode, so a bad value is an error, never a silent truncation.
- If a batch is rejected, the loader finds the exact row, logs it and stops.
- Money is read as text and converted to Decimal, so it never passes through a float.

Connection settings come from .env (see src/db.py). No credentials in this file.
"""

import logging
import sys
import time
from decimal import Decimal
from pathlib import Path

import pandas as pd

from db import get_engine

PROJECT_ROOT = Path(__file__).resolve().parent.parent
PROCESSED_DIR = PROJECT_ROOT / "data" / "processed"
CHUNK_SIZE = 5_000

# Strict mode: invalid or too-long values raise errors instead of being changed silently
STRICT_SQL_MODE = ("STRICT_ALL_TABLES,NO_ZERO_IN_DATE,NO_ZERO_DATE,"
                   "ERROR_FOR_DIVISION_BY_ZERO,ONLY_FULL_GROUP_BY,NO_ENGINE_SUBSTITUTION")

# Parents before children. Deleting uses the reverse order.
LOAD_ORDER = ["dim_date", "dim_customer", "dim_product", "dim_seller",
              "fact_order", "fact_order_item", "fact_payment", "fact_review",
              "etl_quality_log"]

ZIP_COLUMNS = {"customer_zip_code_prefix": str, "seller_zip_code_prefix": str}

log = logging.getLogger("load")


class LoadError(Exception):
    """Raised for any problem that must stop the load."""


# ---------------------------------------------------------------------------
# Reading and converting the CSVs
# ---------------------------------------------------------------------------
def read_processed(name, money_cols=(), datetime_cols=(), date_cols=()):
    """Read one processed CSV with the right types.

    - zip prefixes stay text (leading zeros)
    - money columns are read as text, then turned into exact Decimals
    - datetime columns become timestamps, date-only columns become plain dates
    """
    path = PROCESSED_DIR / f"{name}.csv"
    if not path.exists():
        raise LoadError(f"{path.name} not found. Run src/01_clean.py first.")
    dtypes = dict(ZIP_COLUMNS)
    dtypes.update({col: str for col in money_cols})
    df = pd.read_csv(path, dtype=dtypes)

    for col in money_cols:
        df[col] = df[col].map(Decimal)
    for col in datetime_cols:
        df[col] = pd.to_datetime(df[col])
    for col in date_cols:
        df[col] = pd.to_datetime(df[col]).dt.date
    return df


def flags_to_int(df):
    """CSV booleans (True/False) become 1/0 for TINYINT(1) columns."""
    for col in df.columns:
        if df[col].dtype == bool:
            df[col] = df[col].astype(int)
    return df


def to_rows(df):
    """Turn a DataFrame into plain Python tuples, with NaN / NaT / NA replaced by None (SQL NULL)."""
    clean = df.astype(object).where(df.notna(), None)
    return list(clean.itertuples(index=False, name=None))


# ---------------------------------------------------------------------------
# Preparing each table
# ---------------------------------------------------------------------------
def build_dim_date(orders):
    """One row per day, from 1 January of the first order year to 31 December of the last.

    Full years were chosen at Checkpoint A, so every order, delivery and review date fits.
    """
    first_year = orders["order_purchase_timestamp"].min().year
    last_year = orders["order_purchase_timestamp"].max().year
    days = pd.date_range(f"{first_year}-01-01", f"{last_year}-12-31", freq="D")
    return pd.DataFrame({
        "date_key": days.date,
        "year": days.year,
        "quarter": days.quarter,
        "month": days.month,
        "month_name": days.month_name(),
        "year_month_key": days.strftime("%Y-%m"),
        "day_of_month": days.day,
        "day_of_week": days.day_of_week + 1,          # pandas: Monday = 0, so +1 gives ISO 1-7
        "day_name": days.day_name(),
        "is_weekend": (days.day_of_week >= 5).astype(int),
    })


def prepare_tables():
    """Read every processed CSV and shape it to match its MySQL table, in load order."""
    orders = read_processed(
        "orders",
        datetime_cols=["order_purchase_timestamp", "order_approved_at",
                       "order_delivered_carrier_date", "order_delivered_customer_date"],
        date_cols=["order_estimated_delivery_date"])

    products = read_processed("products")
    # Measurements are whole numbers; Int64 keeps blanks as NULL instead of turning 40 into 40.0
    measure_cols = ["product_name_length", "product_description_length", "product_photos_qty",
                    "product_weight_g", "product_length_cm", "product_height_cm", "product_width_cm"]
    for col in measure_cols:
        products[col] = products[col].astype("Int64")

    reviews = read_processed("order_reviews", datetime_cols=["review_creation_date", "review_answer_timestamp"])
    # Stable surrogate key: the row's position in the CSV (1, 2, 3 ...), identical on every reload
    reviews.insert(0, "review_key", range(1, len(reviews) + 1))

    quality_log = read_processed("etl_quality_log").rename(columns={"file": "file_name", "step": "step_name"})
    quality_log.insert(0, "log_id", range(1, len(quality_log) + 1))

    tables = {
        "dim_date": build_dim_date(orders),
        "dim_customer": read_processed("customers"),
        "dim_product": products,
        "dim_seller": read_processed("sellers"),
        # order_purchase_date is not in the CSV: MySQL computes it (generated column)
        "fact_order": orders,
        "fact_order_item": read_processed("order_items", money_cols=["price", "freight_value"],
                                          datetime_cols=["shipping_limit_date"]),
        "fact_payment": read_processed("order_payments", money_cols=["payment_value"]),
        "fact_review": reviews,
        "etl_quality_log": quality_log,
    }
    return {name: flags_to_int(tables[name]) for name in LOAD_ORDER}


# ---------------------------------------------------------------------------
# Writing to MySQL
# ---------------------------------------------------------------------------
def check_columns_match(conn, table, df):
    """Every CSV column must exist in the MySQL table, so nothing is silently left out."""
    db_cols = {row[0] for row in conn.exec_driver_sql(f"SHOW COLUMNS FROM {table}")}
    unknown = [c for c in df.columns if c not in db_cols]
    if unknown:
        raise LoadError(f"{table}: columns not in the MySQL table: {unknown}")


def clear_tables(conn):
    """Delete existing rows, children first, so foreign keys are never violated."""
    for table in reversed(LOAD_ORDER):
        deleted = conn.exec_driver_sql(f"DELETE FROM {table}").rowcount
        log.info("cleared %-16s %9d old rows", table, deleted)


def find_rejected_row(conn, insert_sql, chunk, chunk_start):
    """After a batch fails, insert its rows one by one to find and report the bad row."""
    for offset, row in enumerate(chunk):
        try:
            conn.exec_driver_sql(insert_sql, row)
        except Exception as err:
            return f"row {chunk_start + offset + 1} of the CSV was rejected: {err.orig if hasattr(err, 'orig') else err}\n  values: {row}"
    return "the batch failed but no single row failed on its own"


def insert_table(conn, table, df):
    """Insert a DataFrame in chunks. Stops at the first rejected row."""
    check_columns_match(conn, table, df)
    cols = ", ".join(df.columns)
    placeholders = ", ".join(["%s"] * len(df.columns))
    insert_sql = f"INSERT INTO {table} ({cols}) VALUES ({placeholders})"
    rows = to_rows(df)

    started = time.perf_counter()
    for start in range(0, len(rows), CHUNK_SIZE):
        chunk = rows[start:start + CHUNK_SIZE]
        try:
            conn.exec_driver_sql(insert_sql, chunk)
        except Exception:
            raise LoadError(f"{table}: " + find_rejected_row(conn, insert_sql, chunk, start))

    loaded = conn.exec_driver_sql(f"SELECT COUNT(*) FROM {table}").scalar()
    if loaded != len(df):
        raise LoadError(f"{table}: expected {len(df)} rows but the table has {loaded}")
    log.info("loaded  %-16s %9d rows in %5.1f s", table, loaded, time.perf_counter() - started)


def main():
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
    started = time.perf_counter()

    try:
        tables = prepare_tables()
    except LoadError as err:
        sys.exit(f"ERROR: {err}")
    log.info("read %d tables from data/processed", len(tables))

    engine = get_engine()
    with engine.connect() as conn:
        conn.exec_driver_sql(f"SET SESSION sql_mode = '{STRICT_SQL_MODE}'")
        conn.exec_driver_sql("SET SESSION foreign_key_checks = 1")
        try:
            # SQLAlchemy has already begun a transaction on this connection: everything below is one unit
            clear_tables(conn)
            for name, df in tables.items():
                insert_table(conn, name, df)
            conn.commit()
        except Exception as err:
            conn.rollback()
            log.error("Load FAILED and was rolled back. The database is unchanged.")
            sys.exit(f"ERROR: {err}")

    total = sum(len(df) for df in tables.values())
    log.info("Done: %d rows in %d tables, committed in %.1f s", total, len(tables), time.perf_counter() - started)


if __name__ == "__main__":
    main()
