"""Tool implementations — a thin caller over the ei.* database functions.

The invariants used to live here, which was fine while the app was the only thing
writing to the graph. It no longer is: the sweep skill writes too, and a second write
path that reimplements the rules is a second set of bugs. So the rules moved down into
Postgres (migrations ei_resolvers, ei_record_functions, ei_record_beliefs_and_structure)
where neither caller can route around them:

  - a belief is attributed and never overwrites another holder's
  - held_by may never be an AI actor
  - consensus recomputes on a trigger, so no write path can skip it
  - an external actor is recorded but never placed in the client's structure
  - names resolve to actors, nodes, assets and departments the same way everywhere

This module's only job now is to keep the tool-call signatures the agent knows, and to
translate them into one function call each.
"""

import json

from .db import execute, fetch_one


def _call(fn: str, *args) -> str:
    """Every ei.record_* function returns a single line of text for the agent."""
    placeholders = ", ".join(["%s"] * len(args))
    row = fetch_one(f"select ei.{fn}({placeholders}) as r", tuple(args))
    return (row or {}).get("r") or f"{fn} returned nothing"


def _ensure_actor(org_id, name, kind="person", email=None) -> str:
    """Find-or-create, so a receiver named in the screener exists as a role rather than
    being invented as a person by whatever mentions them first."""
    return fetch_one("select ei.actor_id(%s,%s,%s,%s) as id",
                     (org_id, name, kind, email))["id"]


def _src(source: dict | None):
    """Provenance travels as one jsonb argument: type, ref, label, excerpt, date, by."""
    return json.dumps(source) if source else None


# ── the graph ──────────────────────────────────────────────────────────────────

def record_node(org_id, session_id, name, purpose=None, performed_by=None,
                owner=None, parent=None, notes=None, source=None) -> str:
    return _call("record_node", org_id, session_id, name, purpose, performed_by,
                 owner, parent, notes, _src(source))


def record_edge(org_id, session_id, from_node, to_node, edge_type,
                asset=None, confidence="medium", notes=None, source=None) -> str:
    return _call("record_edge", org_id, session_id, from_node, to_node, edge_type,
                 asset, confidence, notes, _src(source))


def record_asset(org_id, session_id, name, format, asset_type=None,
                 typical_location=None, source=None) -> str:
    return _call("record_asset", org_id, session_id, name, format, asset_type,
                 typical_location, _src(source))


def record_framework(org_id, session_id, node, name, description=None) -> str:
    return _call("record_framework", org_id, session_id, node, name, description)


def record_ai_use(org_id, session_id, node, sanctioned=None,
                  visible_downstream=None, since=None) -> str:
    return _call("record_ai_use", org_id, session_id, node, sanctioned,
                 visible_downstream, since)


def record_expectation(org_id, session_id, node, kind, statement, held_by, confidence,
                       volunteered=None, band=None, testable=None, archetype=None,
                       contested_with=None, notes=None, source=None) -> str:
    return _call("record_expectation", org_id, session_id, node, kind, statement,
                 held_by, confidence, volunteered, band, testable, archetype,
                 contested_with, notes, _src(source))


def record_workflow_fact(org_id, session_id, workflow, key, value, source=None) -> str:
    return _call("record_workflow_fact", org_id, session_id, workflow, key, value,
                 _src(source))


# ── beliefs and structure ──────────────────────────────────────────────────────

def record_setup_item(org_id, session_id, key, value, confidence="medium",
                      held_by=None, source_kind="client", is_synthesis=False,
                      source=None) -> str:
    return _call("record_setup_item", org_id, session_id, key, value, confidence,
                 held_by, source_kind, is_synthesis, _src(source))


def record_department(org_id, session_id, name=None, remit=None,
                      objectives=None, led_by=None, parent=None) -> str:
    return _call("record_department", org_id, session_id, name, remit,
                 objectives, led_by, parent)


def record_team_member(org_id, session_id, name, job_title=None, department=None,
                       reports_to=None, seniority=None, email=None) -> str:
    return _call("record_team_member", org_id, session_id, name, job_title,
                 department, reports_to, seniority, email)


# ── session bookkeeping (no graph invariants, stays here) ──────────────────────

def build_from_screener(org_id: str, session_id: str, subject_actor: str,
                        produces: list, receives: list, systems: str | None,
                        most_problematic: str | None = None) -> dict:
    """Turn the screener into nodes, actors and edges deterministically.

    No model judgement is needed to know that "I produce X and hand it to Y" is a node
    with an outbound edge. Doing it here rather than through tool calls makes the
    scaffold reliable and leaves the agent to spend its turns on the part that is
    actually hard.
    """
    created = {"nodes": [], "edges": [], "actors": []}

    for item in produces or []:
        name = (item.get("name") or "").strip()
        if not name:
            continue
        record_node(org_id, session_id, name=name, performed_by=subject_actor)
        created["nodes"].append(name)
        receiver = (item.get("receiver") or "").strip()
        if receiver:
            # the receiver holds the standard; the interview finds out what it is
            _ensure_actor(org_id, receiver, "role")
            record_node(org_id, session_id, name=name, owner=receiver)
            created["actors"].append(receiver)

    for item in receives or []:
        name = (item.get("name") or "").strip()
        if not name:
            continue
        record_asset(org_id, session_id, name=name,
                     format=(item.get("format") or "unstructured").strip(),
                     typical_location=(systems or None))
        created["nodes"].append(f"(input) {name}")
        source = (item.get("source") or "").strip()
        if source:
            _ensure_actor(org_id, source, "role")
            created["actors"].append(source)

    return created


def set_calibration(org_id, session_id, result, note=None) -> str:
    execute(
        "update ei.session set calibration_result = %s, notes = coalesce(notes,'') || %s "
        "where id = %s",
        (result, f" | calibration {result}: {note or ''}", session_id),
    )
    if result == "failed":
        return ("calibration FAILED — from here, trust only volunteered content. "
                "Mark anything they merely agreed with as volunteered=false.")
    return "calibration passed — confirmations from this subject are trustworthy"
