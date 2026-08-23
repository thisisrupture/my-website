"""Connection pool to the Supabase Postgres holding the `ei` schema."""
import os
from contextlib import contextmanager

from psycopg_pool import ConnectionPool
from psycopg.rows import dict_row

DATABASE_URL = os.environ.get("DATABASE_URL")
if not DATABASE_URL:
    raise RuntimeError(
        "DATABASE_URL is not set. Use the Supabase connection string "
        "(Project settings -> Database -> Connection string -> URI, session pooler)."
    )

pool = ConnectionPool(
    DATABASE_URL,
    min_size=1,
    max_size=5,
    kwargs={
        "row_factory": dict_row,
        # Supabase's transaction pooler (:6543) cannot carry prepared statements
        # across connections, and psycopg auto-prepares after a few repeats — which
        # fails intermittently rather than immediately, so it is a nasty one to
        # diagnose. Disabling preparation costs almost nothing at this query volume
        # and makes the app work on either pooler port.
        "prepare_threshold": None,
    },
)


@contextmanager
def cursor():
    with pool.connection() as conn:
        with conn.cursor() as cur:
            yield cur


def fetch_all(sql: str, params: tuple = ()) -> list[dict]:
    with cursor() as cur:
        cur.execute(sql, params)
        return cur.fetchall()


def fetch_one(sql: str, params: tuple = ()) -> dict | None:
    with cursor() as cur:
        cur.execute(sql, params)
        return cur.fetchone()


def execute(sql: str, params: tuple = ()) -> dict | None:
    """INSERT/UPDATE, returning the row when the statement has RETURNING."""
    with cursor() as cur:
        cur.execute(sql, params)
        if cur.description:
            return cur.fetchone()
        return None
