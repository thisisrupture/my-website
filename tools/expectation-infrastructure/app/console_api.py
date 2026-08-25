"""Consultant-facing API. Everything here is behind Basic auth; nothing here is
ever reachable from an employee's interview link."""

import os
import secrets

from fastapi import APIRouter, Depends, HTTPException, status
from fastapi.security import HTTPBasic, HTTPBasicCredentials
from pydantic import BaseModel

from .db import execute, fetch_all, fetch_one

router = APIRouter()
_basic = HTTPBasic()

CONSOLE_USER = os.environ.get("CONSOLE_USER", "rupture")
CONSOLE_PASSWORD = os.environ.get("CONSOLE_PASSWORD")


def require_console(creds: HTTPBasicCredentials = Depends(_basic)) -> str:
    if not CONSOLE_PASSWORD:
        raise HTTPException(500, "CONSOLE_PASSWORD is not set — the console is disabled")
    ok_user = secrets.compare_digest(creds.username, CONSOLE_USER)
    ok_pass = secrets.compare_digest(creds.password, CONSOLE_PASSWORD)
    if not (ok_user and ok_pass):
        raise HTTPException(
            status.HTTP_401_UNAUTHORIZED, "not authorised",
            headers={"WWW-Authenticate": "Basic"},
        )
    return creds.username


class GapRef(BaseModel):
    """A gap has no row of its own — ei.v_gaps is computed — so its identity is the
    node it sits on and the rule that fired."""
    key: str
    rule: str


class NewInvite(BaseModel):
    org_id: str
    person_name: str
    job_title: str | None = None
    department_id: str | None = None
    gaps: list[GapRef] = []


@router.get("/clients")
def clients(_=Depends(require_console)):
    return fetch_all("""
        select o.id, o.name, o.sector, o.ambition,
               (select count(*) from ei.node n where n.org_id = o.id) as nodes,
               (select count(*) from ei.expectation e where e.org_id = o.id
                  and e.valid_to is null) as expectations,
               (select count(*) from ei.session s where s.org_id = o.id) as sessions,
               (select count(*) from ei.v_gaps g where g.org_id = o.id) as open_questions,
               (select count(*) from ei.v_context_gaps c
                  where c.org_id = o.id and c.required and not c.captured) as setup_missing
        from ei.org o order by o.name
    """)


@router.get("/client/{org_id}")
def client(org_id: str, _=Depends(require_console)):
    org = fetch_one("select id, name, sector, ambition, isolation, recording_tag, "
                    "client_folder_id, working_folder_id "
                    "from ei.org where id = %s", (org_id,))
    if not org:
        raise HTTPException(404, "unknown client")
    return {
        "org": org,
        "context": fetch_all(
            "select key, ord, label, why, required, captured, stage, stage_name, "
            "section, beliefs, distinct_beliefs, synthesised "
            "from ei.v_context_gaps where org_id = %s order by stage, ord", (org_id,)),
        "stages": fetch_all(
            "select stage, stage_name, captured, items, required_missing "
            "from ei.v_stage_readiness where org_id = %s order by stage", (org_id,)),
        # the synthesis if one exists, otherwise the most recent belief
        "context_values": {
            r["key"]: r["value"] for r in fetch_all(
                "select distinct on (key) key, value from ei.org_context "
                "where org_id = %s order by key, is_synthesis desc, captured_at desc",
                (org_id,))
        },
        # who said what, so divergence is inspectable rather than just counted
        "context_beliefs": fetch_all(
            "select c.key, c.value, c.confidence, a.name as held_by, a.job_title "
            "from ei.org_context c left join ei.actor a on a.id = c.held_by "
            "where c.org_id = %s and c.held_by is not null order by c.key, a.name",
            (org_id,)),
        "departments": fetch_all(
            "select d.id, d.name, d.remit, "
            "(select count(*) from ei.node n where n.department_id = d.id) as nodes "
            "from ei.department d where d.org_id = %s order by d.name", (org_id,)),
        "people": fetch_all(
            "select a.id, a.name, a.actor_kind, a.job_title, a.is_external, "
            "d.name as department, "
            "(select count(*) from ei.expectation e where e.held_by = a.id "
            "   and e.valid_to is null) as holds "
            "from ei.actor a left join ei.department d on d.id = a.department_id "
            "where a.org_id = %s order by a.actor_kind, a.name", (org_id,)),
        "coverage": fetch_all(
            "select c.node_id, c.key, c.name, c.owner, c.performed_by, c.expectations, c.holders, "
            "c.has_output, c.has_process, c.has_fit, c.has_threshold, c.contested, "
            "d.name as department "
            "from ei.v_coverage c join ei.node n on n.id = c.node_id "
            "left join ei.department d on d.id = n.department_id "
            "where c.org_id = %s order by d.name nulls last, c.key", (org_id,)),
        "depth": fetch_all(
            "select * from ei.v_depth_by_scope where org_id = %s order by scope", (org_id,)),
        "gaps": fetch_all(
            "select key, node_id, node_name, rule, question, why, leverage, dependents, "
            "descendants, contested, decision_unowned, who_would_know, "
            "who_would_know_basis, who_would_know_id from ei.v_gaps "
            "where org_id = %s order by leverage desc, key, rule limit 60", (org_id,)),
        "discovery": fetch_all(
            "select session_id, conducted_at, subject, question_count, new_nodes, "
            "new_expectations, non_archetype_expectations, calibration_result "
            "from ei.v_discovery where org_id = %s", (org_id,)),
        "invites": fetch_all(
            "select i.token, i.created_at, i.opened_at, "
            "i.completed_at, i.revoked, a.name as person, d.name as department, "
            "s.gaps, s.still_open, s.questions "
            "from ei.invite i left join ei.actor a on a.id = i.actor_id "
            "left join ei.department d on d.id = i.department_id "
            "left join ei.v_invite_scope s on s.token = i.token "
            "where i.org_id = %s order by i.created_at desc", (org_id,)),
    }


@router.post("/client/{org_id}/recording-tag")
def set_recording_tag(org_id: str, tag: str, _=Depends(require_console)):
    """The token a sweep looks for in a recording's title.

    Recordings carry no email domain — Plaud exposes no folder or label over its API —
    so the title is the only handle a human controls, and this is the token to look for
    in it. Blank it to stop scoping recordings to this client at all."""
    clean = (tag or "").strip()
    try:
        row = execute("update ei.org set recording_tag = %s where id = %s "
                      "returning id, recording_tag", (clean or None, org_id))
    except Exception as exc:
        raise HTTPException(409, "that recording tag already belongs to another client "
                                 "— pick one only this client's calls would carry") from exc
    if not row:
        raise HTTPException(404, "unknown client")
    return row


class Folders(BaseModel):
    """The two Drive folders a client's documents can come from.

    Drive's equivalent of `recording_tag`: which folder a file sits in is the only
    unambiguous statement of whether it is the client's artefact or our own thinking
    about them, and that difference decides whether anything resting on it counts as
    evidence. Both are optional — a client who shares nothing has no client folder — but
    a document found outside both is a question, not a row."""
    client_folder_id: str | None = None
    working_folder_id: str | None = None


@router.post("/client/{org_id}/folders")
def set_folders(org_id: str, body: Folders, _=Depends(require_console)):
    client_id = (body.client_folder_id or "").strip() or None
    working_id = (body.working_folder_id or "").strip() or None
    if client_id and client_id == working_id:
        raise HTTPException(400, "those are the same folder — one holds what the client "
                                 "shared, the other holds what we wrote about them")
    row = execute("update ei.org set client_folder_id = %s, working_folder_id = %s "
                  "where id = %s returning id, client_folder_id, working_folder_id",
                  (client_id, working_id, org_id))
    if not row:
        raise HTTPException(404, "unknown client")
    return row


@router.get("/client/{org_id}/autonomy")
def autonomy(org_id: str, _=Depends(require_console)):
    """How much autonomy each node supports, and the reason for every downgrade.

    Computed from what binds the node — inherited fit included — rather than from
    anyone's opinion, so it cannot drift from the graph. Every reason is also a piece of
    work that would raise the grade, which is what makes this a worklist rather than a
    verdict."""
    return fetch_all(
        "select node_id, node_name, owner, effective_grade as grade, "
        "effective_human_call as human_call, reasons, overridden, overridden_by, "
        "binding_expectations, outputs, outputs_with_criterion, contested_binding, "
        "stale_binding, unstructured_inputs, gates_in "
        "from ei.v_autonomy where org_id = %s "
        "order by array_position(array['autonomous','assist','human_only','unmapped'], "
        "effective_grade), node_name", (org_id,))


@router.get("/node/{node_id}/binding")
def binding(node_id: str, _=Depends(require_console)):
    """Everything that must be satisfied at one node, inherited constraints included."""
    return fetch_all(
        "select kind, statement, criterion, band, testable, confidence, contested, "
        "held_by, contested_with, origin_node_name, inherited, distance, "
        "last_confirmed, freshness from ei.binding(%s)", (node_id,))


@router.get("/client/{org_id}/documents")
def documents(org_id: str, _=Depends(require_console)):
    """What the map has read, and how much of it rests on each thing.

    `rows_resting_on_it` is the number worth looking at: a document carrying twenty rows
    is load-bearing in a way nobody decided, and one carrying none was read and found
    empty, which is also worth knowing before somebody reads it again."""
    return fetch_all(
        "select document_id, title, source_class, location, authored_by, doc_date, "
        "source_ref, passages, rows_resting_on_it, added_at, last_seen_at "
        "from ei.v_documents where org_id = %s "
        "order by rows_resting_on_it desc, title", (org_id,))


@router.get("/client/{org_id}/passages")
def passages(org_id: str, q: str | None = None, limit: int = 100,
             _=Depends(require_console)):
    """Search what has already been cited, or list it."""
    if q and q.strip():
        return fetch_all(
            "select title, source_class, locator, excerpt, source_ref "
            "from ei.find_passage(%s, %s) limit %s", (org_id, q.strip(), limit))
    return fetch_all(
        "select d.title, d.source_class, p.locator, p.excerpt, d.source_ref "
        "from ei.passage p join ei.document d on d.id = p.document_id "
        "where p.org_id = %s order by p.captured_at desc limit %s", (org_id, limit))


@router.post("/invite")
def create_invite(body: NewInvite, _=Depends(require_console)):
    actor = fetch_one(
        "select id from ei.actor where org_id = %s and lower(name) = lower(%s)",
        (body.org_id, body.person_name),
    )
    if actor:
        actor_id = actor["id"]
        if body.department_id or body.job_title:
            execute(
                "update ei.actor set department_id = coalesce(%s, department_id), "
                "job_title = coalesce(%s, job_title) where id = %s",
                (body.department_id, body.job_title, actor_id),
            )
    else:
        actor_id = execute(
            "insert into ei.actor (org_id, name, actor_kind, job_title, department_id) "
            "values (%s,%s,'person',%s,%s) returning id",
            (body.org_id, body.person_name, body.job_title, body.department_id),
        )["id"]

    token = secrets.token_urlsafe(16)
    execute(
        "insert into ei.invite (token, org_id, department_id, actor_id) "
        "values (%s,%s,%s,%s)",
        (token, body.org_id, body.department_id, actor_id),
    )

    # The question text is copied out of the queue as it stands now, rather than looked
    # up when the link is opened. The graph moves; a person who opens this on Thursday
    # should be asked what they were sent to answer on Monday.
    scoped = 0
    for g in body.gaps:
        row = fetch_one(
            "select node_id, question, why from ei.v_gaps "
            "where org_id = %s and key = %s and rule = %s limit 1",
            (body.org_id, g.key, g.rule))
        if not row:
            continue          # the gap closed between loading the page and sending
        execute(
            "insert into ei.invite_gap (token, node_id, node_key, rule, question, why) "
            "values (%s,%s,%s,%s,%s,%s) on conflict do nothing",
            (token, row["node_id"], g.key, g.rule, row["question"], row["why"]))
        scoped += 1

    if not scoped:
        # An unscoped link is the old behaviour wearing new clothes: a general
        # conversation that wanders, produces recognisable-sounding standards and
        # closes nothing. Refuse it rather than create it.
        execute("delete from ei.invite where token = %s", (token,))
        raise HTTPException(400, "point the link at at least one open gap — an "
                                 "interview scoped to nothing closes nothing")

    return {"token": token, "path": f"/i/{token}", "gaps": scoped}


@router.get("/client/{org_id}/sources")
def sources(org_id: str, node_id: str | None = None, limit: int = 300,
            _=Depends(require_console)):
    """Every row's evidence. A hand correction shows as a hand correction — that is the
    whole reason this exists."""
    return fetch_all(
        "select id, target_type, about, source_type, source_label, source_ref, "
        "source_date, excerpt, captured_at, captured_by, session_id, session_date, "
        "session_subject, is_hand_correction, node_id from ei.v_sources "
        "where org_id = %s and (%s::uuid is null or node_id = %s::uuid) "
        "order by captured_at desc limit %s",
        (org_id, node_id, node_id, limit),
    )


class Correction(BaseModel):
    """A judgement of Kristian's, written into the graph by hand.

    It goes in as evidence with source_type 'note' and captured_by set, which is what
    makes it visible in Sources as a correction rather than as something a client said.
    No new column, and no way to smuggle a decision in as a finding."""
    org_id: str
    target_type: str
    target_id: str
    note: str


@router.post("/correction")
def record_correction(body: Correction, who: str, _=Depends(require_console)):
    if body.target_type not in ("node", "expectation", "edge", "asset", "actor",
                                "context"):
        raise HTTPException(400, "unknown target type")
    row = fetch_one(
        "select ei.attach_evidence(%s,%s,%s,'note',null,'hand correction',%s,"
        "current_date,%s,null) as id",
        (body.org_id, body.target_type, body.target_id, body.note, who))
    return {"evidence_id": (row or {}).get("id")}


@router.post("/questions")
def question_list(body: NewInvite, _=Depends(require_console)):
    """The other route out of the queue: a list of questions to take into a conversation
    run by a person, rather than a link to one run by the agent.

    Nothing is written. The transcript is what closes the gaps, on the next skill run,
    and pretending otherwise here would put a session in the record that never happened.
    """
    out = []
    for g in body.gaps:
        row = fetch_one(
            "select key, rule, question, why, who_would_know, who_would_know_basis, "
            "leverage, dependents, contested from ei.v_gaps "
            "where org_id = %s and key = %s and rule = %s limit 1",
            (body.org_id, g.key, g.rule))
        if row:
            out.append(row)
    if not out:
        raise HTTPException(400, "none of those gaps are still open")
    return {"person": body.person_name, "questions": out}


@router.post("/invite/{token}/revoke")
def revoke_invite(token: str, _=Depends(require_console)):
    execute("update ei.invite set revoked = true where token = %s", (token,))
    return {"ok": True}


@router.get("/session/{session_id}")
def session_transcript(session_id: str, _=Depends(require_console)):
    return {
        "session": fetch_one("select * from ei.v_discovery where session_id = %s", (session_id,)),
        "transcript": fetch_all(
            "select role, content, created_at from ei.session_message "
            "where session_id = %s order by created_at", (session_id,)),
    }


# ── deletion ───────────────────────────────────────────────────────────────────
# Nothing here is soft-deleted. These are for clearing test data and correcting
# setup mistakes; once a client engagement is real, prefer revoking and
# effective-dating over deleting, because the record of what a standard USED to be
# is itself part of the product.

@router.get("/client/{org_id}/impact")
def delete_impact(org_id: str, _=Depends(require_console)):
    """What would be destroyed. Shown before anything is."""
    return fetch_one("""
        select o.name,
          (select count(*) from ei.node n where n.org_id = o.id)            as nodes,
          (select count(*) from ei.expectation e where e.org_id = o.id)     as expectations,
          (select count(*) from ei.edge x where x.org_id = o.id)            as edges,
          (select count(*) from ei.actor a where a.org_id = o.id)           as people,
          (select count(*) from ei.department d where d.org_id = o.id)      as departments,
          (select count(*) from ei.session s where s.org_id = o.id)         as sessions,
          (select count(*) from ei.org_context c where c.org_id = o.id)     as context_items
        from ei.org o where o.id = %s""", (org_id,))


@router.delete("/client/{org_id}")
def delete_client(org_id: str, confirm_name: str, _=Depends(require_console)):
    """Typing the name is the guard. Everything cascades — this is not recoverable."""
    org = fetch_one("select id, name from ei.org where id = %s", (org_id,))
    if not org:
        raise HTTPException(404, "unknown client")
    if confirm_name.strip().lower() != org["name"].strip().lower():
        raise HTTPException(400, f'type the client name exactly to confirm: "{org["name"]}"')
    execute("delete from ei.org where id = %s", (org_id,))
    return {"deleted": org["name"]}


@router.post("/client/{org_id}/reset")
def reset_client(org_id: str, _=Depends(require_console)):
    """Wipe the captured map but keep the client, their setup context, departments
    and people. This is the one you want while testing the interview."""
    execute("delete from ei.session where org_id = %s", (org_id,))   # cascades messages
    execute("delete from ei.node where org_id = %s", (org_id,))      # cascades expectations, edges
    execute("delete from ei.asset where org_id = %s", (org_id,))
    execute("delete from ei.framework where org_id = %s", (org_id,))
    execute("delete from ei.invite where org_id = %s", (org_id,))
    return {"ok": True}


@router.delete("/person/{actor_id}")
def delete_person(actor_id: str, force: bool = False, _=Depends(require_console)):
    a = fetch_one("select id, name from ei.actor where id = %s", (actor_id,))
    if not a:
        raise HTTPException(404, "unknown person")
    holds = fetch_one(
        "select count(*) as n from ei.expectation where held_by = %s and valid_to is null",
        (actor_id,))["n"]
    if holds and not force:
        raise HTTPException(409,
            f'{a["name"]} holds {holds} standard(s). Deleting them would orphan the '
            f"single most important field on those rows. Re-send with force=true to "
            f"delete the standards as well.")
    if holds:
        execute("delete from ei.expectation where held_by = %s", (actor_id,))
    execute("delete from ei.actor where id = %s", (actor_id,))
    return {"deleted": a["name"], "standards_removed": holds if force else 0}


@router.delete("/department/{dept_id}")
def delete_department(dept_id: str, _=Depends(require_console)):
    d = fetch_one("select id, name from ei.department where id = %s", (dept_id,))
    if not d:
        raise HTTPException(404, "unknown department")
    orphaned = fetch_one(
        "select count(*) as n from ei.node where department_id = %s", (dept_id,))["n"]
    execute("delete from ei.department where id = %s", (dept_id,))
    return {"deleted": d["name"], "nodes_now_unscoped": orphaned}


@router.delete("/node/{org_id}/{node_key}")
def delete_node(org_id: str, node_key: str, _=Depends(require_console)):
    n = fetch_one("select id, name from ei.node where org_id = %s and key = %s",
                  (org_id, node_key))
    if not n:
        raise HTTPException(404, "unknown node")
    execute("delete from ei.node where id = %s", (n["id"],))
    return {"deleted": n["name"]}


@router.delete("/session/{session_id}")
def delete_session(session_id: str, keep_captured: bool = True, _=Depends(require_console)):
    """Scrap a bad interview. By default the rows it captured stay — delete those
    separately if the session was nonsense rather than merely abandoned."""
    if not keep_captured:
        execute("delete from ei.expectation where session_id = %s", (session_id,))
    execute("update ei.invite set session_id = null where session_id = %s", (session_id,))
    execute("delete from ei.session where id = %s", (session_id,))
    return {"ok": True}
