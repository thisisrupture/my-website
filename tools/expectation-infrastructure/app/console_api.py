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


class NewInvite(BaseModel):
    org_id: str
    person_name: str
    job_title: str | None = None
    department_id: str | None = None
    mode: str = "depth"
    scope_note: str | None = None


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
    org = fetch_one("select id, name, sector, ambition, isolation from ei.org where id = %s",
                    (org_id,))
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
        "skeleton": fetch_all(
            "select c.key, c.name, c.owner, c.performed_by, c.expectations, c.holders, "
            "c.has_output, c.has_process, c.has_fit, c.has_threshold, c.contested, "
            "d.name as department, n.in_skeleton "
            "from ei.v_coverage c join ei.node n on n.id = c.node_id "
            "left join ei.department d on d.id = n.department_id "
            "where c.org_id = %s order by d.name nulls last, c.key", (org_id,)),
        "depth": fetch_all(
            "select * from ei.v_depth_by_scope where org_id = %s order by scope", (org_id,)),
        "gaps": fetch_all(
            "select key, rule, question, why, priority from ei.v_gaps "
            "where org_id = %s order by priority, key limit 30", (org_id,)),
        "discovery": fetch_all(
            "select session_id, conducted_at, subject, question_count, new_nodes, "
            "new_expectations, non_archetype_expectations, calibration_result "
            "from ei.v_discovery where org_id = %s", (org_id,)),
        "readiness": fetch_all(
            "select key, workflow, department, item, ord, label, why, derived, satisfied "
            "from ei.v_skeleton_readiness where org_id = %s order by workflow, ord",
            (org_id,)),
        "invites": fetch_all(
            "select i.token, i.mode, i.scope_note, i.created_at, i.opened_at, "
            "i.completed_at, i.revoked, a.name as person, d.name as department "
            "from ei.invite i left join ei.actor a on a.id = i.actor_id "
            "left join ei.department d on d.id = i.department_id "
            "where i.org_id = %s order by i.created_at desc", (org_id,)),
    }


class Transcript(BaseModel):
    org_id: str
    person_name: str
    job_title: str | None = None
    department_id: str | None = None
    mode: str = "skeleton"
    text: str


@router.post("/transcript")
def ingest_transcript(body: Transcript, _=Depends(require_console)):
    """A human ran the interview. Feed the transcript in and it lands in the same
    tables through the same writers."""
    from .interview import extract

    actor = fetch_one("select id from ei.actor where org_id = %s and lower(name) = lower(%s)",
                      (body.org_id, body.person_name))
    actor_id = actor["id"] if actor else execute(
        "insert into ei.actor (org_id, name, actor_kind, job_title, department_id) "
        "values (%s,%s,'person',%s,%s) returning id",
        (body.org_id, body.person_name, body.job_title, body.department_id))["id"]

    session = execute(
        "insert into ei.session (org_id, subject_role, department_id, mode, question_count, "
        "calibration_result, notes) values (%s,%s,%s,%s,0,'not_run',%s) returning id",
        (body.org_id, actor_id, body.department_id, body.mode,
         "Transcript of an interview conducted by a human, ingested rather than run in-app."),
    )["id"]
    execute("insert into ei.session_message (session_id, role, content) values (%s,'user',%s)",
            (session, body.text))

    summary, made = extract(body.org_id, session, body.text)
    execute("insert into ei.session_message (session_id, role, content) values (%s,'assistant',%s)",
            (session, summary))
    return {"session_id": session, "summary": summary, "captured": len(made)}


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
        "insert into ei.invite (token, org_id, department_id, actor_id, mode, scope_note) "
        "values (%s,%s,%s,%s,%s,%s)",
        (token, body.org_id, body.department_id, actor_id, body.mode, body.scope_note),
    )
    return {"token": token, "path": f"/i/{token}"}


@router.post("/invite/{token}/revoke")
def revoke_invite(token: str, _=Depends(require_console)):
    execute("update ei.invite set revoked = true where token = %s", (token,))
    return {"ok": True}


@router.post("/skeleton/{org_id}/toggle")
def toggle_skeleton(org_id: str, node_key: str, _=Depends(require_console)):
    row = execute(
        "update ei.node set in_skeleton = not in_skeleton "
        "where org_id = %s and key = %s returning key, in_skeleton",
        (org_id, node_key),
    )
    if not row:
        raise HTTPException(404, "unknown node")
    return row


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
