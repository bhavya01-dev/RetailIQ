"""
db.py: shared MySQL connection helper for RetailIQ.

Connection settings come from the .env file in the project root (copy .env.example).
No credentials live in code, and this module never prints or logs the password.

Also runs a .sql file statement by statement:
    python src/db.py sql/01_schema.sql
"""

import logging
import os
import sys
from pathlib import Path

from dotenv import load_dotenv
from sqlalchemy import create_engine
from sqlalchemy.engine import URL
from sqlalchemy.exc import OperationalError

PROJECT_ROOT = Path(__file__).resolve().parent.parent
REQUIRED_SETTINGS = ["MYSQL_HOST", "MYSQL_PORT", "MYSQL_USER", "MYSQL_PASSWORD", "MYSQL_DATABASE"]

log = logging.getLogger("db")


def read_settings():
    """Load .env and return the MySQL settings. Stops with a clear message if any are missing."""
    env_file = PROJECT_ROOT / ".env"
    if not env_file.exists():
        sys.exit("ERROR: .env not found. Copy .env.example to .env and fill in your MySQL settings.")
    load_dotenv(env_file)
    missing = [name for name in REQUIRED_SETTINGS if not os.getenv(name)]
    if missing:
        # Only the names of missing settings are shown, never any values
        sys.exit(f"ERROR: these settings are empty or missing in .env: {', '.join(missing)}")
    return {name: os.getenv(name) for name in REQUIRED_SETTINGS}


def get_engine(use_database=True):
    """Create a SQLAlchemy engine for MySQL.

    use_database=False connects to the server without selecting a database,
    which the schema script needs because it drops and recreates the database.
    """
    s = read_settings()
    # URL.create handles special characters in the password safely
    url = URL.create(
        drivername="mysql+pymysql",
        username=s["MYSQL_USER"],
        password=s["MYSQL_PASSWORD"],
        host=s["MYSQL_HOST"],
        port=int(s["MYSQL_PORT"]),
        database=s["MYSQL_DATABASE"] if use_database else None,
        query={"charset": "utf8mb4"},
    )
    engine = create_engine(url)
    check_connection(engine)
    return engine


def check_connection(engine):
    """Try to connect once, and turn a login failure into a short, clear message.

    The MySQL error text names the user and host but never contains the password.
    """
    try:
        with engine.connect():
            pass
    except OperationalError as err:
        sys.exit(
            f"ERROR: could not connect to MySQL: {err.orig}\n"
            "Check that the server is running (pgrep -lx mysqld), that the user exists, "
            "and that MYSQL_USER / MYSQL_PASSWORD in .env match it."
        )


def split_sql_statements(sql_text):
    """Split a .sql file into statements.

    Our convention (see sql/01_schema.sql): comments start with '--' and every
    statement ends with ';'. Comment text is removed before splitting.
    """
    lines = []
    for line in sql_text.splitlines():
        code = line.split("--", 1)[0]  # drop the comment part of the line
        if code.strip():
            lines.append(code.rstrip())
    return [stmt.strip() for stmt in "\n".join(lines).split(";") if stmt.strip()]


def run_sql_file(path):
    """Run every statement of a .sql file in order. Stops at the first error."""
    statements = split_sql_statements(Path(path).read_text())
    engine = get_engine(use_database=False)
    with engine.connect() as conn:
        for number, stmt in enumerate(statements, start=1):
            first_line = stmt.splitlines()[0]
            try:
                conn.exec_driver_sql(stmt)
            except Exception as err:
                sys.exit(f"ERROR in statement {number} ({first_line}):\n{err}")
            log.info("ok %2d/%d  %s", number, len(statements), first_line)
        conn.commit()
    log.info("Ran %d statements from %s", len(statements), path)


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
    if len(sys.argv) != 2:
        sys.exit("Usage: python src/db.py path/to/file.sql")
    run_sql_file(sys.argv[1])
