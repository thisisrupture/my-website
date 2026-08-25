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

BASE = os.environ.get("APP_BASE", "http://127.0.0.1:8000")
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
            "insert into ei.session (org_id, subject_role, department_id, "
            "question_count, calibration_result) values (%s,%s,%s,0,'not_run') "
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


# F5 was "the audit script must be able to reach its end". The script is gone
# (docs/app-purpose-and-shape.md), and with it the two checks that walked it. The fix
# it protected — ei.audit_progress judging structural items from the structure rather
# than from ei.org_context — went with the script. The name-guard and evidence checks
# below are what stopped that class of bug at the source, and they stay.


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


# ── G1: the gap queue must rank by structural leverage, not by rule ───────────

def _tender_fixture(c):
    """A small spine with one contested, unowned node hanging off it, plus one node
    nothing depends on. Predictable enough that the ordering can be asserted."""
    c.call("record_node", c.org, c.session, "Tender process", "Win bids", None,
           "Alex Mercer", None, None, None)
    for stage, owner in (("Qualification", "Alex Mercer"),
                         ("Pricing build", None),
                         ("Submission", "Priya Raman")):
        c.call("record_node", c.org, c.session, stage, None, None, owner,
               "Tender process", None, None)
    # an island: no parent, no edges, nothing riding on it
    c.call("record_node", c.org, c.session, "Coffee order", None, None,
           "Priya Raman", None, None, None)
    c.call("record_edge", c.org, c.session, "Qualification", "Pricing build",
           "informational", None, "high", None, None)
    c.call("record_edge", c.org, c.session, "Pricing build", "Submission",
           "informational", None, "high", None, None)
    # two people, two incompatible standards, nobody authorised to settle it
    c.call("record_expectation", c.org, c.session, "Pricing build", "output",
           "Margin floor of 18%", "Alex Mercer", "high", True, None, True,
           None, None, None, None)
    c.call("record_expectation", c.org, c.session, "Pricing build", "output",
           "Whatever wins the bid", "Priya Raman", "high", True, None, True,
           None, "Alex Mercer", None, None)


@check("G1", "the contested, unowned node with work downstream tops the queue")
def g1_top(c):
    _tender_fixture(c)
    top = c.one("select key, rule, leverage, contested, decision_unowned "
                "from ei.v_gaps where org_id = %s order by leverage desc, key, rule "
                "limit 1", c.org)
    pricing = c.one("select key from ei.node where org_id = %s and name = 'Pricing build'",
                    c.org)["key"]
    return (top["key"] == pricing and top["contested"] == 1
            and top["decision_unowned"]), f"{top}"


@check("G1", "a node nothing depends on sinks, however many rules it trips")
def g1_island(c):
    _tender_fixture(c)
    island = c.one("select key from ei.node where org_id = %s and name = 'Coffee order'",
                   c.org)["key"]
    rows = c.one("select min(leverage) as lo, max(leverage) as hi from ei.v_gaps "
                 "where org_id = %s and key = %s", c.org, island)
    others = c.one("select max(leverage) as hi from ei.v_gaps "
                   "where org_id = %s and key <> %s", c.org, island)
    return rows["hi"] == 0 and others["hi"] > 0, f"island {rows['hi']}, best other {others['hi']}"


@check("G1", "subtree size counts: the root inherits leverage from what sits beneath it")
def g1_subtree(c):
    _tender_fixture(c)
    row = c.one("select descendants, dependents from ei.v_node_leverage "
                "where org_id = %s and name = 'Tender process'", c.org)
    return row["descendants"] == 3, f"{row}"


@check("G1", "priority is gone — nothing in the queue carries a guessed number")
def g1_no_priority(c):
    cols = [r["column_name"] for r in c.conn.execute(
        "select column_name from information_schema.columns "
        "where table_schema='ei' and table_name='v_gaps'").fetchall()]
    return "priority" not in cols and "leverage" in cols, f"{sorted(cols)}"


# ── G2: every gap must name who would know ───────────────────────────────────

@check("G2", "the owner is asked first, and the basis says why them")
def g2_owner(c):
    _tender_fixture(c)
    row = c.one("select who_would_know, who_would_know_basis from ei.v_gaps "
                "where org_id = %s and key = (select key from ei.node "
                "where org_id = %s and name = 'Submission') limit 1", c.org, c.org)
    return (row["who_would_know"] == "Priya Raman"
            and "answers for" in row["who_would_know_basis"]), f"{row}"


@check("G2", "with no owner it falls through to someone who already holds a standard")
def g2_fallthrough(c):
    _tender_fixture(c)
    row = c.one("select who_would_know_basis from ei.v_gaps where org_id = %s "
                "and key = (select key from ei.node where org_id = %s "
                "and name = 'Pricing build') limit 1", c.org, c.org)
    return row["who_would_know_basis"] == "already holds a standard here", f"{row}"


@check("G2", "an AI is never who would know")
def g2_never_ai(c):
    c.conn.execute("select ei.actor_id(%s,'Claude','ai')", (c.org,))
    c.call("record_node", c.org, c.session, "Draft the summary", None, "Claude",
           None, None, None, None)
    row = c.one("select who_would_know from ei.v_gaps where org_id = %s "
                "and key = (select key from ei.node where org_id = %s "
                "and name = 'Draft the summary') limit 1", c.org, c.org)
    return row["who_would_know"] != "Claude", f"{row}"


@check("G2", "a gap nobody can be attributed to says so rather than inventing someone")
def g2_nobody(c):
    c.call("record_node", c.org, c.session, "Orphaned step", None, None, None,
           None, None, None)
    row = c.one("select who_would_know from ei.v_gaps where org_id = %s "
                "and key = (select key from ei.node where org_id = %s "
                "and name = 'Orphaned step') limit 1", c.org, c.org)
    return row["who_would_know"] is None, f"{row}"


# ── G3: an invite must know which gaps it exists to close ────────────────────

@check("G3", "a link scoped to nothing is refused, not created")
def g3_unscoped(c):
    r = requests.post(f"{BASE}/api/console/invite", auth=AUTH, json={
        "org_id": str(c.org), "person_name": "Priya Raman", "gaps": []})
    n = c.one("select count(*) as n from ei.invite where org_id = %s", c.org)["n"]
    return r.status_code == 400 and n == 0, f"{r.status_code} {r.text[:90]}"


@check("G3", "the gaps a link was sent to close are recorded against it")
def g3_scoped(c):
    _tender_fixture(c)
    gaps = c.conn.execute(
        "select key, rule from ei.v_gaps where org_id = %s "
        "order by leverage desc, key, rule limit 2", (c.org,)).fetchall()
    r = requests.post(f"{BASE}/api/console/invite", auth=AUTH, json={
        "org_id": str(c.org), "person_name": "Priya Raman",
        "gaps": [{"key": g["key"], "rule": g["rule"]} for g in gaps]})
    token = r.json()["token"]
    scope = c.one("select gaps, still_open from ei.v_invite_scope where token = %s", token)
    return scope["gaps"] == 2 and scope["still_open"] == 2, f"{scope}"


@check("G3", "the question travels with the link, so a later graph change cannot rewrite it")
def g3_frozen(c):
    _tender_fixture(c)
    g = c.one("select key, rule, question from ei.v_gaps where org_id = %s "
              "and rule = 'no_owner' limit 1", c.org)
    r = requests.post(f"{BASE}/api/console/invite", auth=AUTH, json={
        "org_id": str(c.org), "person_name": "Priya Raman",
        "gaps": [{"key": g["key"], "rule": g["rule"]}]})
    token = r.json()["token"]
    # close the gap underneath the link
    c.call("record_node", c.org, c.session, "Pricing build", None, None,
           "Alex Mercer", None, None, None)
    still = c.one("select count(*) as n from ei.v_gaps where org_id = %s "
                  "and key = %s and rule = 'no_owner'", c.org, g["key"])["n"]
    kept = c.one("select question from ei.invite_gap where token = %s", token)
    return still == 0 and kept["question"] == g["question"], (
        f"queue now {still}, link still asks: {kept['question'][:50]}…")


# ── G4: a hand correction must never read as evidence ────────────────────────

@check("G4", "a correction lands as a note, stamped with who made it")
def g4_note(c):
    _tender_fixture(c)
    node = c.one("select id from ei.node where org_id = %s and name = 'Pricing build'",
                 c.org)
    r = requests.post(f"{BASE}/api/console/correction?who=Kristian", auth=AUTH, json={
        "org_id": str(c.org), "target_type": "node", "target_id": str(node["id"]),
        "note": "They call this the cost model, not the pricing build."})
    row = c.one("select source_type, captured_by, is_hand_correction, about "
                "from ei.v_sources where id = %s", r.json()["evidence_id"])
    return (row["source_type"] == "note" and row["captured_by"] == "Kristian"
            and row["is_hand_correction"]), f"{row}"


@check("G4", "what an interview captured is not a correction")
def g4_not_note(c):
    _tender_fixture(c)
    row = c.one("select count(*) as n from ei.v_sources where org_id = %s "
                "and is_hand_correction", c.org)
    return row["n"] == 0, f"{row['n']} corrections before anyone made one"


# ── G5: the interview must open on the gaps the link was sent to close ───────

@check("G5", "the agent's context names the gaps this session exists to close")
def g5_scope_reaches_agent(c):
    _tender_fixture(c)
    g = c.one("select key, rule, question from ei.v_gaps where org_id = %s "
              "and rule = 'contested_unowned' limit 1", c.org)
    r = requests.post(f"{BASE}/api/console/invite", auth=AUTH, json={
        "org_id": str(c.org), "person_name": "Priya Raman",
        "gaps": [{"key": g["key"], "rule": g["rule"]}]})
    token = r.json()["token"]
    session = requests.post(f"{BASE}/api/invite/{token}/session").json()["session_id"]

    from app.interview import _context
    ctx = _context(str(c.org), session)
    return ("opened against" in ctx and g["question"] in ctx), (
        "named the gap" if g["question"] in ctx else ctx[-400:])


@check("G5", "a session with no link falls back to the live queue, ranked")
def g5_fallback(c):
    _tender_fixture(c)
    from app.interview import _context
    ctx = _context(str(c.org), str(c.session))
    top = c.one("select question from ei.v_gaps where org_id = %s "
                "order by leverage desc, key, rule limit 1", c.org)["question"]
    return ("No frozen scope" in ctx and top in ctx), (
        "fell back and led with the most load-bearing gap"
        if top in ctx else ctx[-400:])


@check("G5", "the frozen scope survives the gap closing underneath it")
def g5_frozen_scope(c):
    _tender_fixture(c)
    g = c.one("select key, rule, question from ei.v_gaps where org_id = %s "
              "and rule = 'no_owner' limit 1", c.org)
    r = requests.post(f"{BASE}/api/console/invite", auth=AUTH, json={
        "org_id": str(c.org), "person_name": "Priya Raman",
        "gaps": [{"key": g["key"], "rule": g["rule"]}]})
    token = r.json()["token"]
    session = requests.post(f"{BASE}/api/invite/{token}/session").json()["session_id"]
    # somebody answers for it now, so the gap leaves the queue
    c.call("record_node", c.org, c.session, "Pricing build", None, None,
           "Alex Mercer", None, None, None)
    from app.interview import _context
    ctx = _context(str(c.org), session)
    gone = c.one("select count(*) as n from ei.v_gaps where org_id = %s and key = %s "
                 "and rule = 'no_owner'", c.org, g["key"])["n"]
    return gone == 0 and g["question"] in ctx, (
        "queue no longer lists it, the session still asks it"
        if g["question"] in ctx else "the session lost its scope")


# ── G6: a recording tag must scope exactly one client ────────────────────────

@check("G6", "a client can be created with a recording tag")
def g6_create(c):
    r = requests.post(f"{BASE}/api/orgs", json={
        "name": f"Tagged {uuid.uuid4().hex[:6]}", "domains": ["tagged-co.test"],
        "recording_tag": f"TAG{uuid.uuid4().hex[:6].upper()}"})
    if r.status_code != 200:
        return False, f"{r.status_code} {r.text[:120]}"
    row = c.one("select recording_tag from ei.org where id = %s", r.json()["org_id"])
    c.conn.execute("delete from ei.org where id = %s", (r.json()["org_id"],))
    return bool(row["recording_tag"]), f"{row}"


@check("G6", "the same tag cannot scope two clients")
def g6_unique(c):
    tag = f"TAG{uuid.uuid4().hex[:6].upper()}"
    first = requests.post(f"{BASE}/api/orgs", json={
        "name": f"First {uuid.uuid4().hex[:6]}", "domains": ["first-co.test"],
        "recording_tag": tag})
    second = requests.post(f"{BASE}/api/orgs", json={
        "name": f"Second {uuid.uuid4().hex[:6]}", "domains": ["second-co.test"],
        "recording_tag": tag})
    kept = c.one("select count(*) as n from ei.org where lower(recording_tag) = lower(%s)",
                 tag)["n"]
    for r in (first, second):
        if r.status_code == 200:
            c.conn.execute("delete from ei.org where id = %s", (r.json()["org_id"],))
    return (first.status_code == 200 and second.status_code == 409 and kept == 1), (
        f"first {first.status_code}, second {second.status_code}, rows {kept}")


@check("G6", "case does not let a duplicate through")
def g6_case(c):
    tag = f"TAG{uuid.uuid4().hex[:6].upper()}"
    first = requests.post(f"{BASE}/api/orgs", json={
        "name": f"First {uuid.uuid4().hex[:6]}", "domains": ["first-co.test"],
        "recording_tag": tag})
    second = requests.post(f"{BASE}/api/orgs", json={
        "name": f"Second {uuid.uuid4().hex[:6]}", "domains": ["second-co.test"],
        "recording_tag": tag.lower()})
    for r in (first, second):
        if r.status_code == 200:
            c.conn.execute("delete from ei.org where id = %s", (r.json()["org_id"],))
    return second.status_code == 409, f"lowercase duplicate got {second.status_code}"


# ── G7: nobody arbitrates their own argument ─────────────────────────────────
# Found by the Northwind fixture: decision_unowned used to read "contested, and no
# authorising edge into the node", which an unrelated gate on a *preceding* step
# satisfied. The finding — three people saying nobody settles the argument — never
# reached the queue.

def _contested_node(c, owner):
    """A node with two people disagreeing on it, owned by `owner` (or nobody)."""
    c.call("record_node", c.org, c.session, "Pricing build", None, None, owner,
           None, None, None)
    c.call("record_expectation", c.org, c.session, "Pricing build", "output",
           "Margin floor of 18%", "Alex Mercer", "high", True, None, True,
           None, None, None, None)
    c.call("record_expectation", c.org, c.session, "Pricing build", "output",
           "Whatever wins the bid", "Priya Raman", "high", True, None, True,
           None, "Alex Mercer", None, None)


@check("G7", "an owner who is party to the argument cannot arbitrate it")
def g7_owner_is_party(c):
    _contested_node(c, "Alex Mercer")          # Alex holds one of the two views
    row = c.one("select decision_unowned, leverage from ei.v_node_leverage "
                "where org_id = %s and name = 'Pricing build'", c.org)
    return row["decision_unowned"], f"{row}"


@check("G7", "an owner outside the argument settles it")
def g7_owner_is_neutral(c):
    _contested_node(c, "Dana Whitmore")        # Dana holds neither view
    row = c.one("select decision_unowned, leverage from ei.v_node_leverage "
                "where org_id = %s and name = 'Pricing build'", c.org)
    return not row["decision_unowned"], f"{row}"


@check("G7", "no owner at all means nobody arbitrates")
def g7_no_owner(c):
    _contested_node(c, None)
    row = c.one("select decision_unowned from ei.v_node_leverage "
                "where org_id = %s and name = 'Pricing build'", c.org)
    return row["decision_unowned"], f"{row}"


@check("G7", "a gate on the work upstream does not count as authority over the standard")
def g7_gate_is_not_authority(c):
    _contested_node(c, "Alex Mercer")
    c.call("record_node", c.org, c.session, "Qualification", None, None,
           "Dana Whitmore", None, None, None)
    # exactly the shape that used to silence the rule
    c.call("record_edge", c.org, c.session, "Qualification", "Pricing build",
           "authorising", None, "high", None, None)
    row = c.one("select decision_unowned from ei.v_node_leverage "
                "where org_id = %s and name = 'Pricing build'", c.org)
    fired = c.one("select count(*) as n from ei.v_gaps where org_id = %s "
                  "and rule = 'contested_unowned'", c.org)["n"]
    return row["decision_unowned"] and fired > 0, (
        f"unowned={row['decision_unowned']}, queue rows={fired}")


# ── G8: coverage must have an area to report by ──────────────────────────────

@check("G8", "a node with no department of its own is scoped by whoever answers for it")
def g8_scope_falls_back(c):
    c.call("record_team_member", c.org, c.session, "Dana Whitmore", "Commercial Director",
           "Commercial", None, "exec", "dana@scratch-co.test")
    c.call("record_node", c.org, c.session, "Pricing build", None, None,
           "Dana Whitmore", None, None, None)
    c.call("record_expectation", c.org, c.session, "Pricing build", "output",
           "Margin floor of 18%", "Dana Whitmore", "high", True, None, True,
           None, None, None, None)
    rows = c.conn.execute("select scope, known_nodes from ei.v_depth_by_scope "
                          "where org_id = %s", (c.org,)).fetchall()
    scopes = {r["scope"] for r in rows}
    return "Commercial" in scopes, f"{sorted(scopes)}"


@check("G8", "with no owner and no department it is still reported, as unassigned")
def g8_unassigned_survives(c):
    # p_session => null, which is how a sweep writes. With a session, record_node
    # inherits that session's department and the node is never really unscoped.
    c.call("record_node", c.org, None, "Orphan step", None, None, None,
           None, None, None)
    rows = c.conn.execute("select scope from ei.v_depth_by_scope where org_id = %s",
                          (c.org,)).fetchall()
    return "(unassigned)" in {r["scope"] for r in rows}, f"{[r['scope'] for r in rows]}"


# ── D1: a document is evidence or it is our own thinking, never both ─────────

@check("D1", "a document outside both folders is refused, not filed under the likelier one")
def d1_refuses_unclassified(c):
    try:
        c.call("record_document", c.org, "Stray deck", "drive-stray-1", "unknown",
               None, None, None, None, "test")
        return False, "an unclassified document was accepted"
    except Exception as exc:
        c.conn.rollback()
        return "client or rupture" in str(exc), str(exc).splitlines()[0][:110]


@check("D1", "the folder class cannot be changed by a later call")
def d1_class_is_sticky(c):
    c.call("record_document", c.org, "Bid process v3", "drive-1", "client",
           None, None, None, None, "test")
    out = c.call("record_document", c.org, "Bid process v3", "drive-1", "rupture",
                 None, None, None, None, "test")
    held = c.one("select source_class from ei.document where org_id=%s and source_ref=%s",
                 c.org, "drive-1")["source_class"]
    return held == "client" and "already recorded" in out, f"{held} :: {out[:80]}"


@check("D1", "a passage needs a document first, and the same sentence is stored once")
def d1_passage_needs_document(c):
    try:
        c.call("cite_passage", c.org, "drive-404", "some sentence", None, "test")
        return False, "a passage was stored against no document"
    except Exception as exc:
        c.conn.rollback()
    c.call("record_document", c.org, "Bid process v3", "drive-1", "client",
           None, None, None, None, "test")
    line = "Pricing cannot start until the feasibility pack has landed."
    c.call("cite_passage", c.org, "drive-1", line, "§ 4", "test")
    again = c.call("cite_passage", c.org, "drive-1", line, "§ 4", "test")
    n = c.one("select count(*) as n from ei.passage where org_id=%s", c.org)["n"]
    return n == 1 and "already held" in again, f"{n} passage(s) :: {again[:60]}"


@check("D1", "a whole document pasted in is refused; a passage is a passage")
def d1_ceiling(c):
    c.call("record_document", c.org, "Bid process v3", "drive-1", "client",
           None, None, None, None, "test")
    try:
        c.call("cite_passage", c.org, "drive-1", "x" * 2100, None, "test")
        return False, "2100 characters was accepted as a citation"
    except Exception as exc:
        c.conn.rollback()
        return "not a document" in str(exc), str(exc).splitlines()[0][:110]


@check("D1", "a cited passage can be found again by searching for it")
def d1_findable(c):
    c.call("record_document", c.org, "Bid process v3", "drive-1", "client",
           None, None, None, None, "test")
    c.call("cite_passage", c.org, "drive-1",
           "Pricing cannot start until the feasibility pack has landed and been "
           "signed off by Delivery.", "§ 4 Handoffs", "test")
    hits = c.all("select title, locator from ei.find_passage(%s, %s)",
                 c.org, "feasibility pack")
    return len(hits) == 1, f"{[(h['title'], h['locator']) for h in hits]}"


@check("D1", "a row resting on a Rupture document is marked as our own writing")
def d1_laundering_visible(c):
    # the failure this catches: Kristian's own read of a client comes back later
    # looking like something the client said, because both are just "a document"
    c.call("record_document", c.org, "KW first read", "drive-kw-1", "rupture",
           None, None, None, None, "test")
    c.conn.execute(
        "select ei.record_node(p_org=>%s, p_session=>null, p_name=>%s, p_src=>%s::jsonb)",
        (c.org, "Feasibility pack",
         '{"type":"document","ref":"drive-kw-1","label":"KW first read",'
         '"excerpt":"the design slot is the real constraint"}'))
    row = c.one("select document_title, is_our_own_writing from ei.v_citations "
                "where org_id=%s", c.org)
    return bool(row and row["is_our_own_writing"]), f"{row}"


# ── A1: what binds a node, and how much autonomy that supports ───────────────

def _tree(c, *, fit_testable=False, criterion="every figure carries a source and a date"):
    """Root with an inherited fit constraint, a child with a testable output standard."""
    c.call("record_team_member", c.org, c.session, "Dana Whitmore", "MD",
           "Commercial", None, "exec", "dana@scratch-co.test")
    c.call("record_team_member", c.org, c.session, "Ravi Chandra", "Head of Delivery",
           "Delivery", None, "lead", "ravi@scratch-co.test")
    c.call("record_node", c.org, None, "Win bids", "the ambition", None,
           "Dana Whitmore", None, None, None)
    c.call("record_node", c.org, None, "Feasibility pack", None, None,
           "Ravi Chandra", "Win bids", None, None)
    c.call("record_expectation", c.org, None, "Win bids", "fit",
           "Nothing may contradict the clinical positioning", "Dana Whitmore",
           "high", None, None, fit_testable, None, None, None, None, None)
    c.call("record_expectation", c.org, None, "Feasibility pack", "output",
           "Every figure carries a traceable source", "Ravi Chandra",
           "high", None, None, True, None, None, None, None, criterion)
    return c.one("select id from ei.node where org_id=%s and name=%s",
                 c.org, "Feasibility pack")["id"]


@check("A1", "fit inherits down; output and process do not")
def a1_fit_inherits(c):
    child = _tree(c)
    rows = c.all("select kind, inherited, distance, origin_node_name "
                 "from ei.binding(%s) order by inherited", child)
    kinds = {(r["kind"], r["inherited"]) for r in rows}
    ok = ("output", False) in kinds and ("fit", True) in kinds and len(rows) == 2
    parent = c.all("select kind, inherited from ei.binding("
                   "(select id from ei.node where org_id=%s and name='Win bids'))", c.org)
    # the output written on the child must not appear on the parent
    ok = ok and {r["kind"] for r in parent} == {"fit"}
    return ok, f"child={[(r['kind'], r['inherited'], r['distance']) for r in rows]} " \
               f"parent={[r['kind'] for r in parent]}"


@check("A1", "an inherited constraint that is judgement makes the node human-only")
def a1_judgement_blocks(c):
    child = _tree(c, fit_testable=False)
    row = c.one("select grade, human_call, reasons from ei.v_autonomy where node_id=%s",
                child)
    return row["grade"] == "human_only", f"{row['grade']} :: {row['reasons']}"


@check("A1", "with every binding standard testable and an owner, the node is autonomous")
def a1_autonomous(c):
    child = _tree(c, fit_testable=True)
    row = c.one("select grade, reasons from ei.v_autonomy where node_id=%s", child)
    return row["grade"] == "autonomous", f"{row['grade']} :: {row['reasons']}"


@check("A1", "a testable standard with no written test still needs a person")
def a1_criterion_gates_autonomy(c):
    # the honest version of "testable": an agent can be told a standard exists and still
    # have no way to check its own work against it. That is assist, not autonomy.
    child = _tree(c, fit_testable=True, criterion=None)
    row = c.one("select grade, reasons from ei.v_autonomy where node_id=%s", child)
    return row["grade"] == "assist" and any("no written test" in r for r in row["reasons"]), \
        f"{row['grade']} :: {row['reasons']}"


@check("A1", "a contested standard drops it to assist and names an arbiter above it")
def a1_contested_assists(c):
    child = _tree(c, fit_testable=True)
    c.call("record_expectation", c.org, None, "Feasibility pack", "output",
           "Every figure is site-level", "Dana Whitmore", "high", None, None, True,
           None, "Ravi Chandra", None, None, None)
    row = c.one("select grade, reasons from ei.v_autonomy where node_id=%s", child)
    who = c.all("select actor_name, basis from ei.interrupt_target(%s,'contested')", child)
    # Ravi owns the node and is party to the contest, so the arbiter must climb to Dana —
    # who is the other party. Nobody is above it, and the answer must say so rather than
    # naming one of the two people arguing.
    names = {w["actor_name"] for w in who}
    return (row["grade"] == "assist" and len(who) == 1
            and not (names & {"Ravi Chandra", "Dana Whitmore"})), \
        f"{row['grade']} :: {[(w['actor_name'], w['basis'][:48]) for w in who]}"


@check("A1", "the owner arbitrates when the owner is not one of the people disagreeing")
def a1_arbiter_is_owner(c):
    child = _tree(c, fit_testable=True)
    c.call("record_team_member", c.org, c.session, "Sam Okoye", "Data Lead",
           "Delivery", None, "senior", "sam@scratch-co.test")
    c.call("record_team_member", c.org, c.session, "Priya Raman", "Bid Manager",
           "Commercial", None, "senior", "priya@scratch-co.test")
    c.call("record_expectation", c.org, None, "Feasibility pack", "output",
           "Every figure is site-level", "Sam Okoye", "high", None, None, True,
           None, "Priya Raman", None, None, None)
    who = c.one("select actor_name, basis from ei.interrupt_target(%s,'contested')", child)
    return who and who["actor_name"] == "Ravi Chandra", f"{who}"


@check("A1", "acceptance goes to the owner, and a gate to whoever signs it off")
def a1_targets(c):
    child = _tree(c, fit_testable=True)
    c.call("record_node", c.org, None, "Qualification", None, None, "Dana Whitmore",
           None, None, None)
    c.call("record_edge", c.org, None, "Qualification", "Feasibility pack",
           "authorising", None, "high", None, None)
    acc = c.one("select actor_name from ei.interrupt_target(%s,'acceptance')", child)
    gate = c.one("select actor_name from ei.interrupt_target(%s,'gate')", child)
    grade = c.one("select grade from ei.v_autonomy where node_id=%s", child)["grade"]
    return (acc and acc["actor_name"] == "Ravi Chandra"
            and gate and gate["actor_name"] == "Dana Whitmore"
            and grade == "assist"), f"accept={acc} gate={gate} grade={grade}"


@check("A1", "a criterion is refused anywhere it could not be checked")
def a1_criterion_scope(c):
    _tree(c)
    out = c.call("record_expectation", c.org, None, "Win bids", "fit",
                 "Must feel premium", "Dana Whitmore", "high", None, None, False,
                 None, None, None, None, "looks premium")
    n = c.one("select count(*) as n from ei.expectation e join ei.node n on n.id=e.node_id "
              "where e.org_id=%s and e.criterion is not null and e.kind <> 'output'",
              c.org)["n"]
    return out.startswith("ERROR") and n == 0, f"{out[:90]} :: {n} bad row(s)"


@check("A1", "an override records what the graph said, and who disagreed with it")
def a1_override(c):
    child = _tree(c, fit_testable=False)
    c.call("record_autonomy_override", child, "assist",
           "Draft it, Ravi accepts.", "Kristian", "the fit constraint is dormant")
    row = c.one("select grade, effective_grade, overridden_by, "
                "(select autonomy->>'computed_grade' from ei.derived_draft d "
                " where d.node_id = %s) as recorded_computed "
                "from ei.v_autonomy where node_id = %s", child, child)
    return (row["grade"] == "human_only" and row["effective_grade"] == "assist"
            and row["overridden_by"] == "Kristian"
            and row["recorded_computed"] == "human_only"), f"{row}"


@check("A1", "a standard nobody has confirmed in a year reads as stale")
def a1_freshness(c):
    child = _tree(c, fit_testable=True)
    c.conn.execute("update ei.expectation set created_at = now() - interval '400 days' "
                   "where org_id = %s", (c.org,))
    rows = c.all("select freshness from ei.binding(%s)", child)
    grade = c.one("select grade, reasons from ei.v_autonomy where node_id=%s", child)
    return ({r["freshness"] for r in rows} == {"stale"}
            and grade["grade"] == "assist"), f"{[r['freshness'] for r in rows]} :: {grade['grade']}"


# ── T1: a client-facing surface that is scoped and narrow ────────────────────

@check("T1", "a connection with no scope set sees nothing at all")
def t1_default_deny(c):
    _tree(c, fit_testable=True)
    c.conn.execute("reset ei.org_id")
    n = c.one("select (select count(*) from ei_client.node) as nodes, "
              "(select count(*) from ei_client.binding) as binding, "
              "(select count(*) from ei_client.autonomy) as autonomy")
    return all(v == 0 for v in n.values()), f"{dict(n)}"


@check("T1", "a scoped connection sees that client and no other")
def t1_scoped(c):
    _tree(c, fit_testable=True)
    tag = uuid.uuid4().hex[:8]
    other = c.one("select ei.create_org(%s, %s, 'Testing') as id",
                  f"Other {tag}", [f"other-{tag}.test"])["id"]
    c.conn.execute("select ei.record_node(%s, null, 'Their work', null, null, null)",
                   (other,))
    c.conn.execute("select set_config('ei.org_id', %s, false)", (str(c.org),))
    names = {r["name"] for r in c.all("select name from ei_client.node")}
    c.conn.execute("reset ei.org_id")
    c.conn.execute("delete from ei.org where id = %s", (other,))
    return "Their work" not in names and "Feasibility pack" in names, f"{sorted(names)}"


@check("T1", "the client surface carries no evidence, excerpts or documents")
def t1_narrow(c):
    cols = c.all("select table_name, column_name from information_schema.columns "
                 "where table_schema = 'ei_client'")
    leaked = sorted({f"{r['table_name']}.{r['column_name']}" for r in cols
                     if r["column_name"] in ("excerpt", "notes", "source_ref",
                                             "captured_by", "session_id")})
    tables = {r["table_name"] for r in cols}
    return not leaked and not (tables & {"evidence", "passage", "document", "session"}), \
        f"leaked={leaked} tables={sorted(tables)}"


@check("T1", "the reader role can read the surface and cannot reach ei at all")
def t1_role_cannot_reach_ei(c):
    _tree(c, fit_testable=True)
    with psycopg.connect(DSN, row_factory=dict_row, autocommit=True) as other:
        other.execute("set role ei_client_reader")
        other.execute("select set_config('ei.org_id', %s, false)", (str(c.org),))
        seen = other.execute("select count(*) as n from ei_client.node").fetchone()["n"]
        try:
            other.execute("select count(*) from ei.evidence")
            return False, "the reader role could read ei.evidence"
        except Exception as exc:
            denied = "permission denied" in str(exc)
    return seen == 2 and denied, f"{seen} nodes visible, ei denied={denied}"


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
