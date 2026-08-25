"""Every SQL snippet in the expectation-map skill, run against a real database.

    python3 tests/check_skill_sql.py

Needs DATABASE_URL pointing at a database loaded from db/schema.sql.

## Why this exists

On 24 August the schema moved and the skill did not. `ei.v_gaps` lost its `priority`
column when the queue started ranking itself on structure, and `ei.invite` lost `mode`
and `scope_note` when an invite started recording which gaps it exists to close. Both
changes were right. Both left the skill holding queries that error on contact with the
database — and nothing noticed, because the skill and the schema live in different
places and nothing bound them together.

Asserting "remember to update the skill" in a README would not have caught it. This does:
it pulls every ```sql block out of skill/ and plans it against a live schema. A dropped
column, a renamed view or a changed signature fails here rather than in front of a client.

## What it does and does not check

EXPLAIN, not execute — so it is read-only and fast, and it still resolves every table,
column and function the query names. That catches the whole class of drift that actually
happened. It cannot tell you a query is *asking the wrong question*; only that the
question is one the database can still answer.

Writes are planned too, not skipped. Plain EXPLAIN produces a plan and executes nothing,
so an INSERT naming a dropped column fails here without a row ever being written — which
matters, because the worst of the two August breakages was in an INSERT.

Blocks that are not runnable statements are skipped on purpose and reported, so the count
is honest: function-signature listings, the tool-call pseudocode for Gmail and Plaud, and
DDL, which cannot be planned without running it.
"""
import os
import re
import sys
from pathlib import Path

import psycopg
from psycopg.rows import dict_row

RED, GRN, YEL, DIM, OFF = "\033[31m", "\033[32m", "\033[33m", "\033[2m", "\033[0m"

ROOT = Path(__file__).resolve().parent.parent
SKILL = ROOT / "skill"

# the placeholders the skill uses in its examples, and something real to stand in
PLACEHOLDERS = [
    ("'…'", "'{org}'"),
    ("'…uuid…'", "'{org}'"),
    ("'<the key>'", "'ambition'"),
    ("'<node name>'", "'a node'"),
    ("'<company name>'", "'a company'"),
    ("'<recent>'", "'2026-01-01'"),
    ("'<the drive file id>'", "'drive-file-1'"),
    # any syntactically valid uuid resolves every column the query names
    ("'<node uuid>'", "'00000000-0000-0000-0000-000000000000'"),
]


def blocks():
    """Every ```sql fence in the skill, with where it came from."""
    for path in sorted(SKILL.rglob("*.md")):
        text = path.read_text()
        for match in re.finditer(r"```sql\n(.*?)```", text, re.S):
            line = text[: match.start()].count("\n") + 1
            yield path.relative_to(ROOT), line, match.group(1).strip()


def statements(block):
    """Split a block into statements, tagging each as runnable or not.

    Reads and writes are both runnable — EXPLAIN plans either without executing. What is
    skipped is a signature listing (`ei.record_node(p_org, …)` with no verb in front of
    it) and DDL, which cannot be planned. Skipping is counted and reported, never silent.
    """
    out = []
    for raw in block.split(";"):
        stripped = re.sub(r"--[^\n]*", "", raw).strip()
        if not stripped:
            continue
        head = stripped.lower()
        if head.startswith(("alter", "create", "drop")):
            # DDL cannot be planned without running it
            out.append(("ddl", stripped))
        elif head.startswith(("insert", "update", "delete", "select", "with")):
            # EXPLAIN plans a write without executing it, which resolves every column it
            # names. This matters: the worst drift on 24 August was in an INSERT, and a
            # checker that skipped writes would have missed it.
            out.append(("run", stripped))
        else:
            out.append(("signature", stripped))
    return out


def main():
    dsn = os.environ.get("DATABASE_URL")
    if not dsn:
        sys.exit("set DATABASE_URL to a database loaded from db/schema.sql")
    if not SKILL.exists():
        sys.exit(f"no skill/ directory at {SKILL}")

    failed = ran = skipped = 0
    with psycopg.connect(dsn, row_factory=dict_row, autocommit=True) as conn:
        org = conn.execute("select id from ei.org limit 1").fetchone()
        if not org:
            # the checks only need a syntactically valid uuid to substitute in; an empty
            # database still resolves every column the query names
            org_id = "00000000-0000-0000-0000-000000000000"
        else:
            org_id = str(org["id"])

        for path, line, block in blocks():
            for kind, stmt in statements(block):
                if kind != "run":
                    skipped += 1
                    continue
                sql = stmt
                for placeholder, replacement in PLACEHOLDERS:
                    sql = sql.replace(placeholder, replacement.format(org=org_id))
                # anything still in angle brackets is prose, not a value we can supply
                if re.search(r"<[^>]+>", sql):
                    skipped += 1
                    continue
                ran += 1
                try:
                    conn.execute("explain " + sql)
                    print(f"  {GRN}ok{OFF}    {path}:{line}  {DIM}{sql.splitlines()[0][:64]}{OFF}")
                except Exception as exc:
                    failed += 1
                    conn.rollback()
                    first = str(exc).strip().splitlines()[0]
                    print(f"  {RED}FAIL{OFF}  {path}:{line}\n        {DIM}{sql[:200]}{OFF}"
                          f"\n        {RED}{first}{OFF}")

    print(f"\n{ran} planned, {skipped} skipped (signatures, DDL, prose placeholders)")
    if failed:
        print(f"{RED}{failed} failing — the skill has drifted from the schema{OFF}")
        sys.exit(1)
    print(f"{GRN}the skill's SQL still matches the schema{OFF}")


main()
