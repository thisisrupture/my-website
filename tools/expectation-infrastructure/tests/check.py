"""Fast checks for F1-F8. No Anthropic calls — seconds, not minutes.

    python3 tests/check.py            # all
    python3 tests/check.py F1 F3      # named

Needs the app running and DATABASE_URL, CONSOLE_USER and CONSOLE_PASSWORD set:

    set -a; . ./.env; set +a
    uvicorn app.main:app &

Each check builds its own scratch org so they are independent and re-runnable.
"""
import os
import sys
import uuid
from pathlib import Path

import psycopg
import requests
from psycopg.rows import dict_row

# runnable from anywhere: the checks import app.interview directly to exercise the
# dispatch layer and the audit checklist without going through HTTP
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

BASE = "http://127.0.0.1:8000"
AUTH = (os.environ["CONSOLE_USER"], os.environ["CONSOLE_PASSWORD"])
DSN = os.environ["DATABASE_URL"]

RED, GRN, DIM, OFF = "\033[31m", "\033[32m", "\033[2m", "\033[0m"


class Ctx:
    """A scratch org plus a session, torn down at the end."""

    def __init__(self, conn, domains=("scratch-co.test",)):
        self.conn = conn
        self.org = conn.execute(
            "select ei.create_org(%s, %s, 'Testing') as id",
            (f"Scratch {uuid.uuid4().hex[:8]}", list(domains)),
        ).fetchone()["id"]
        self.dept = conn.execute(
            "select ei.dept_id(%s,'Commercial') as id", (self.org,)
        ).fetchone()["id"]
        self.subject = conn.execute(
            "select ei.actor_id(%s,'Alex Mercer') as id", (self.org,)
        ).fetchone()["id"]
        conn.execute("update ei.actor set department_id = %s where id = %s",
                     (self.dept, self.subject))
        self.session = conn.execute(
            "insert into ei.session (org_id, subject_role, department_id, mode, "
            "question_count, calibration_result) values (%s,%s,%s,'skeleton',0,'not_run') "
            "returning id", (self.org, self.subject, self.dept)).fetchone()["id"]

    def call(self, fn, *args):
        ph = ", ".join(["%s"] * len(args))
        return self.conn.execute(f"select ei.{fn}({ph}) as r", args).fetchone()["r"]

    def one(self, sql, *args):
        return self.conn.execute(sql, args).fetchone()

    def all(self, sql, *args):
        return self.conn.execute(sql, args).fetchall()

    def drop(self):
        self.conn.execute("delete from ei.org where id = %s", (self.org,))


CHECKS = {}


def check(fid, name):
    def deco(fn):
        CHECKS.setdefault(fid, []).append((name, fn))
        return fn
    return deco


# ── F1: console-created orgs must have a domain ───────────────────────────────

@check("F1", "POST /api/orgs writes an org_domain row")
def f1_domain(c):
    r = requests.post(f"{BASE}/api/orgs", json={
        "name": f"Domainful {uuid.uuid4().hex[:6]}", "sector": "Logistics",
        "domains": ["domainful.test"], "departments": ["Commercial"]})
    if r.status_code != 200:
        return False, f"HTTP {r.status_code}: {r.text[:160]}"
    org = r.json()["org_id"]
    n = c.one("select count(*) as n from ei.org_domain where org_id=%s", org)["n"]
    c.conn.execute("delete from ei.org where id=%s", (org,))
    return n == 1, f"{n} domain row(s)"


@check("F1", "an org with no domain is refused, not silently created")
def f1_refuse(c):
    r = requests.post(f"{BASE}/api/orgs", json={
        "name": f"Domainless {uuid.uuid4().hex[:6]}", "departments": []})
    if r.status_code == 200:
        c.conn.execute("delete from ei.org where id=%s", (r.json()["org_id"],))
        return False, "created with no domain (HTTP 200)"
    return r.status_code in (400, 422), f"HTTP {r.status_code}"


@check("F1", "an external person is kept out of the structure end to end")
def f1_external(c):
    out = c.call("record_team_member", c.org, c.session, "Sara Nkemdirim", "Solicitor",
                 None, None, "senior", "sara@halberd-llp.test")
    row = c.one("select is_external, department_id from ei.actor "
                "where org_id=%s and name=%s", c.org, "Sara Nkemdirim")
    ok = row["is_external"] and row["department_id"] is None
    return ok, f"is_external={row['is_external']} dept={row['department_id']} :: {out[:60]}"


# ── F2: descriptive text must not become a person or a department ─────────────

JUNK_ACTORS = ["No clear owner", "Nobody clearly accountable", "Subject",
               "Subject (Commercial Director)", "Dan Whitcombe and BDM",
               "BDM (joint with Dan Whitcombe)", "TBC", "unknown", "n/a", ""]


@check("F2", "junk owner strings do not create actors")
def f2_actors(c):
    made = []
    for name in JUNK_ACTORS:
        try:
            c.call("record_node", c.org, c.session, f"Node for {name!r}",
                   None, None, name, None, None, None)
        except Exception:
            c.conn.rollback()
        if c.one("select count(*) as n from ei.actor where org_id=%s and name=%s",
                 c.org, name)["n"]:
            made.append(name)
    return not made, f"created: {made}" if made else "none created"


@check("F2", "a node owned by nobody stays unowned, so v_gaps can see it")
def f2_gap(c):
    c.call("record_node", c.org, c.session, "Post-decision review", None, None,
           "No clear owner", None, None, None)
    c.call("record_expectation", c.org, c.session, "Post-decision review", "output",
           "A loss review must name one thing to change", "Alex Mercer", "high",
           None, None, None, None, None, None, None)
    key = c.one("select key from ei.node where org_id=%s and name='Post-decision review'",
                c.org)["key"]
    rules = [r["rule"] for r in c.all(
        "select rule from ei.v_gaps where org_id=%s and key=%s", c.org, key)]
    return "no_owner" in rules, f"gap rules on {key}: {rules}"


@check("F2", "junk department strings do not create departments")
def f2_depts(c):
    before = c.one("select count(*) as n from ei.department where org_id=%s", c.org)["n"]
    for name in ["", "unknown", "TBC", "n/a", "External", "Halberd LLP (external)"]:
        try:
            c.call("record_team_member", c.org, c.session, f"P {name or 'blank'}",
                   None, name, None, None, None)
        except Exception:
            c.conn.rollback()
    after = c.one("select count(*) as n from ei.department where org_id=%s", c.org)["n"]
    names = [r["name"] for r in c.all(
        "select name from ei.department where org_id=%s order by name", c.org)]
    return after == before, f"{before} -> {after}: {names}"


# ── F3: one person, one row ───────────────────────────────────────────────────

@check("F3", "a full name resolves to the actor already stored under a first name")
def f3_shortlong(c):
    c.call("record_team_member", c.org, c.session, "Priya", "Head of Sales",
           "Commercial", None, "senior", None)
    c.call("record_team_member", c.org, c.session, "Priya Raman", "Head of Sales",
           "Commercial", None, "senior", None)
    rows = c.all("select name from ei.actor where org_id=%s and name ilike 'Priya%%'", c.org)
    return len(rows) == 1, f"{[r['name'] for r in rows]}"


@check("F3", "the surviving row keeps the fuller name")
def f3_fuller(c):
    c.call("record_team_member", c.org, c.session, "Tom", None, "Commercial",
           None, None, None)
    c.call("record_team_member", c.org, c.session, "Tom Okafor",
           "Head of Account Management", "Commercial", None, "senior", None)
    rows = [r["name"] for r in c.all(
        "select name from ei.actor where org_id=%s and name ilike 'Tom%%'", c.org)]
    return rows == ["Tom Okafor"], f"{rows}"


@check("F3", "a bare first name finds the person already stored in full")
def f3_reverse(c):
    c.call("record_team_member", c.org, c.session, "Marcus Lyle", "CFO", "Finance",
           None, "exec", None)
    c.call("record_team_member", c.org, c.session, "Marcus", None, "Finance",
           None, None, None)
    rows = [r["name"] for r in c.all(
        "select name from ei.actor where org_id=%s and name ilike 'Marcus%%'", c.org)]
    return rows == ["Marcus Lyle"], f"{rows}"


@check("F3", "an ambiguous first name is refused rather than guessed")
def f3_ambiguous(c):
    c.call("record_team_member", c.org, c.session, "Sam Fletcher", None, None,
           None, None, None)
    c.call("record_team_member", c.org, c.session, "Sam Okoye", None, None,
           None, None, None)
    try:
        c.call("record_team_member", c.org, c.session, "Sam", "BDM", None, None, None, None)
        return False, "resolved silently instead of refusing"
    except Exception as exc:
        c.conn.rollback()
        msg = str(exc).splitlines()[0]
        return "ambiguous" in msg.lower(), msg[:110]


@check("F3", "genuinely different people sharing a first name stay separate")
def f3_distinct(c):
    c.call("record_team_member", c.org, c.session, "Dan Whitcombe", "Bid Manager",
           "Commercial", None, "senior", None)
    c.call("record_team_member", c.org, c.session, "Dan Ferris", "Analyst",
           "Commercial", None, "mid", None)
    rows = sorted(r["name"] for r in c.all(
        "select name from ei.actor where org_id=%s and name ilike 'Dan%%'", c.org))
    return rows == ["Dan Ferris", "Dan Whitcombe"], f"{rows}"


# ── F4: the session's department is not a catch-all ───────────────────────────

@check("F4", "someone named without a department is not absorbed into the subject's")
def f4_ceo(c):
    c.call("record_team_member", c.org, c.session, "Helen Voss", "CEO", None, None,
           "exec", None)
    row = c.one("select d.name from ei.actor a left join ei.department d "
                "on d.id=a.department_id where a.org_id=%s and a.name='Helen Voss'", c.org)
    got = row["name"] if row else "(missing)"
    return got is None, f"department={got}"


@check("F4", "someone reporting to the subject is placed in the subject's area")
def f4_report(c):
    c.call("record_team_member", c.org, c.session, "Priya Raman", "Head of Sales",
           None, "Alex Mercer", "senior", None)
    row = c.one("select d.name from ei.actor a join ei.department d "
                "on d.id=a.department_id where a.org_id=%s and a.name='Priya Raman'", c.org)
    return bool(row) and row["name"] == "Commercial", f"{row}"


@check("F4", "and so is someone reporting to a person already placed there")
def f4_transitive(c):
    c.call("record_team_member", c.org, c.session, "Priya Raman", "Head of Sales",
           None, "Alex Mercer", "senior", None)
    c.call("record_team_member", c.org, c.session, "Jamie Croft", "BDM", None,
           "Priya Raman", "mid", None)
    row = c.one("select d.name from ei.actor a join ei.department d "
                "on d.id=a.department_id where a.org_id=%s and a.name='Jamie Croft'", c.org)
    return bool(row) and row["name"] == "Commercial", f"{row}"


@check("F4", "an explicit department is still honoured")
def f4_explicit(c):
    c.call("record_team_member", c.org, c.session, "Marcus Lyle", "CFO", "Finance",
           None, "exec", None)
    row = c.one("select d.name from ei.actor a join ei.department d "
                "on d.id=a.department_id where a.org_id=%s and a.name='Marcus Lyle'", c.org)
    return bool(row) and row["name"] == "Finance", f"{row}"


# ── F5: the script must be able to reach its end ──────────────────────────────

@check("F5", "structural items can be marked done, so the script advances")
def f5_advance(c):
    from app.interview import AUDIT_SCRIPT, audit_progress
    stuck = [k for _s, k, _q in AUDIT_SCRIPT if k.startswith("__")]
    # nothing recorded yet: every structural item is open
    before = audit_progress(c.org, c.session)
    if any(before[k] for k in stuck):
        return False, "an item was already done before anything was recorded"

    # walk the structural half of the script the way the agent is told to
    c.call("record_department", c.org, c.session, "Commercial", None,
           "Win rate above 30%", None, None)
    c.call("record_node", c.org, c.session, "Tender process", "Win bids", None,
           "Alex Mercer", None, None, None)
    for stage in ("Qualification", "Pricing build"):
        c.call("record_node", c.org, c.session, stage, None, None, "Alex Mercer",
               "Tender process", None, None)
    c.call("record_asset", c.org, c.session, "Client RFP", "unstructured", None, None, None)
    c.call("record_edge", c.org, c.session, "Qualification", "Pricing build",
           "informational", "Client RFP", "high", None, None)
    c.call("record_workflow_fact", c.org, c.session, "Tender process", "break_point",
           "Sits with Finance for days", None)

    after = audit_progress(c.org, c.session)
    open_now = [k for k in stuck if not after[k]]
    return not open_now, f"still open: {open_now}" if open_now else "all eight satisfied"


@check("F5", "the console stage bar agrees with the agent's checklist")
def f5_bar(c):
    from app.interview import AUDIT_SCRIPT, audit_progress
    c.call("record_setup_item", c.org, c.session, "ambition", "Move up-market",
           "high", "Alex Mercer", "client", False, None)
    done = audit_progress(c.org, c.session)
    by_stage = {}
    for stage, key, _q in AUDIT_SCRIPT:
        d = by_stage.setdefault(stage, [0, 0])
        d[1] += 1
        d[0] += int(done[key])
    return by_stage[1] == [1, 1], f"stage totals {by_stage}"


# ── F6: evidence must not duplicate on re-assertion ───────────────────────────

@check("F6", "re-recording the same node with the same source adds no new evidence")
def f6_evidence(c):
    src = '{"type":"interview","label":"audit","excerpt":"they described the bid desk"}'
    for _ in range(5):
        c.call("record_node", c.org, c.session, "Pricing build", "Build the cost model",
               None, None, None, None, src)
    n = c.one("select count(*) as n from ei.evidence e join ei.node d "
              "on d.id=e.target_id where e.org_id=%s and d.name='Pricing build'", c.org)["n"]
    return n == 1, f"{n} evidence rows after 5 identical records"


@check("F6", "a genuinely new source still lands")
def f6_newsource(c):
    a = '{"type":"interview","label":"audit","excerpt":"first account"}'
    b = '{"type":"email","label":"thread with Dan","excerpt":"second account"}'
    c.call("record_node", c.org, c.session, "Proposal writing", None, None, None,
           None, None, a)
    c.call("record_node", c.org, c.session, "Proposal writing", None, None, None,
           None, None, b)
    n = c.one("select count(*) as n from ei.evidence e join ei.node d "
              "on d.id=e.target_id where e.org_id=%s and d.name='Proposal writing'",
              c.org)["n"]
    return n == 2, f"{n} evidence rows for two distinct sources"


# ── F7: one row per stage ─────────────────────────────────────────────────────

@check("F7", "v_stage_readiness returns one row per stage")
def f7_stages(c):
    rows = c.all("select stage, stage_name from ei.v_stage_readiness "
                 "where org_id=%s order by stage", c.org)
    stages = [r["stage"] for r in rows]
    return len(stages) == len(set(stages)), f"{len(rows)} rows, stages {stages}"


# ── F8: a malformed tool call must come back as a usable message, not a 500 ───

@check("F8", "a tool call missing required arguments is returned to the model")
def f8_dispatch(c):
    from app.interview import _dispatch
    out = _dispatch("record_edge", {"from_node": "a", "to_node": "b"}, c.org, c.session)
    return out.startswith("ERROR:") and "edge_type" in out, out[:110]


@check("F8", "and so is one with no arguments at all")
def f8_empty(c):
    from app.interview import _dispatch
    out = _dispatch("record_asset", {}, c.org, c.session)
    return out.startswith("ERROR:"), out[:110]


@check("F8", "an unknown tool name does not take the turn down")
def f8_unknown(c):
    from app.interview import _dispatch
    out = _dispatch("record_vibes", {"x": 1}, c.org, c.session)
    return out.startswith("ERROR:"), out[:110]


# ── runner ────────────────────────────────────────────────────────────────────

def main():
    wanted = [a for a in sys.argv[1:] if a in CHECKS] or list(CHECKS)
    failed = 0
    with psycopg.connect(DSN, row_factory=dict_row, autocommit=True) as conn:
        for fid in wanted:
            print(f"\n{fid}")
            for name, fn in CHECKS[fid]:
                c = Ctx(conn)
                try:
                    ok, detail = fn(c)
                except Exception as exc:
                    ok, detail = False, f"{type(exc).__name__}: {exc}"
                    conn.rollback()
                finally:
                    try:
                        c.drop()
                    except Exception:
                        conn.rollback()
                mark = f"{GRN}pass{OFF}" if ok else f"{RED}FAIL{OFF}"
                failed += not ok
                print(f"  {mark}  {name}\n        {DIM}{detail}{OFF}")
    print(f"\n{failed} failing" if failed else f"\n{GRN}all passing{OFF}")
    sys.exit(1 if failed else 0)


main()
