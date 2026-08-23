"""One origin: API and front end served from the same FastAPI app, so there is no
CORS, no separate deploy, and no second place for the schema to drift."""

import os
from pathlib import Path

from fastapi import Depends, FastAPI, HTTPException
from fastapi.responses import FileResponse, RedirectResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel

from . import queries
from .console_api import require_console, router as console_router
from .db import execute, fetch_all, fetch_one

STATIC = Path(__file__).resolve().parent.parent / "static"

app = FastAPI(title="Expectation Infrastructure", version="0.2.0")
app.include_router(console_router, prefix="/api/console", tags=["console"])


# ── models ─────────────────────────────────────────────────────────────────────

class StartSession(BaseModel):
    org_id: str
    subject_name: str
    subject_kind: str = "person"
    job_title: str | None = None
    department_id: str | None = None


class Message(BaseModel):
    text: str


class NewOrg(BaseModel):
    name: str
    domains: list[str] = []
    sector: str | None = None
    ambition: str | None = None
    departments: list[str] = []


# ── pages ──────────────────────────────────────────────────────────────────────

@app.get("/")
def index():
    return RedirectResponse("/console")


@app.get("/console")
def console_page(_=Depends(require_console)):
    """Your side. Employees never reach this and never see another client."""
    return FileResponse(STATIC / "console.html")


@app.get("/map")
def map_page(_=Depends(require_console)):
    return FileResponse(STATIC / "map.html")


@app.get("/i/{token}")
def interview_page(token: str):
    """Their side. One link, one person, no pickers and no other clients.

    Audit and depth are materially different conversations — a senior person being
    asked about the whole business, versus someone talking about their own in-tray —
    so they get different pages rather than one page with a flag."""
    inv = fetch_one("select mode from ei.invite where token = %s", (token,))
    page = "audit.html" if inv and inv["mode"] == "skeleton" else "interview.html"
    return FileResponse(STATIC / page)


@app.get("/api/invite/{token}")
def api_invite(token: str):
    inv = fetch_one("""
        select i.token, i.mode, i.scope_note, i.revoked, i.session_id,
               o.id as org_id, o.name as org_name,
               d.id as department_id, d.name as department,
               a.id as actor_id, a.name as person, a.job_title
        from ei.invite i
        join ei.org o on o.id = i.org_id
        left join ei.department d on d.id = i.department_id
        left join ei.actor a on a.id = i.actor_id
        where i.token = %s""", (token,))
    if not inv or inv["revoked"]:
        raise HTTPException(404, "This link is no longer active.")
    execute("update ei.invite set opened_at = coalesce(opened_at, now()) where token = %s",
            (token,))
    # the skeleton this person is being asked about, so the screener can propose
    # rather than ask them to construct it
    inv["skeleton"] = fetch_all(
        "select c.key, c.name from ei.v_coverage c join ei.node n on n.id = c.node_id "
        "where c.org_id = %s and n.in_skeleton "
        "and (%s::uuid is null or n.department_id = %s) order by c.key",
        (inv["org_id"], inv["department_id"], inv["department_id"]),
    )
    return inv


@app.post("/api/invite/{token}/session")
def api_invite_session(token: str):
    inv = fetch_one(
        "select token, org_id, department_id, actor_id, mode, session_id, revoked "
        "from ei.invite where token = %s", (token,))
    if not inv or inv["revoked"]:
        raise HTTPException(404, "This link is no longer active.")
    if inv["session_id"]:
        return {"session_id": inv["session_id"], "resumed": True}
    session = execute(
        "insert into ei.session (org_id, subject_role, department_id, mode, "
        "question_count, calibration_result) values (%s,%s,%s,%s,0,'not_run') returning id",
        (inv["org_id"], inv["actor_id"], inv["department_id"], inv["mode"]),
    )
    execute("update ei.invite set session_id = %s where token = %s", (session["id"], token))
    return {"session_id": session["id"], "resumed": False}


@app.get("/healthz")
def healthz():
    fetch_one("select 1 as ok")
    return {"ok": True}


# ── reference data ─────────────────────────────────────────────────────────────

@app.get("/api/orgs")
def api_orgs():
    return queries.orgs()


@app.post("/api/orgs")
def api_create_org(body: NewOrg):
    """Establish a company. Row-level isolation by org_id is the default; nothing a
    company says ever leaves its own rows. What compounds across clients is the
    archetype library, which carries patterns only — illustrations stay in
    ei.archetype_example, inside the tenant."""
    domains = [d.strip() for d in body.domains if d.strip()]
    if not domains:
        # ei.create_org refuses this too. Catching it here gives a usable message
        # instead of a 500, and the reason is worth stating: an org is resolved by
        # email domain, not by name. Without one, every person recorded with an email
        # reads as external, and the sweep can never match this client to a mailbox.
        raise HTTPException(400, "a client needs at least one email domain — it is how "
                                 "people, mail and documents are matched to them")

    if fetch_one("select id from ei.org where lower(name) = lower(%s)", (body.name,)):
        raise HTTPException(409, "a company with that name already exists")

    # every org goes through ei.create_org, so the app cannot create one the sweep
    # skill would be unable to resolve
    try:
        org_id = fetch_one("select ei.create_org(%s,%s,%s) as id",
                           (body.name, domains, body.sector))["id"]
    except Exception as exc:
        raise HTTPException(409, str(exc).strip().splitlines()[0]) from exc

    if body.ambition:
        execute("update ei.org set ambition = %s where id = %s", (body.ambition, org_id))
    for dept in [d.strip() for d in body.departments if d.strip()]:
        execute("insert into ei.department (org_id, name) values (%s,%s)", (org_id, dept))
    return {"org_id": org_id}


@app.get("/api/context")
def api_context(org_id: str):
    """The setup checklist and what has been captured against it. Uncaptured
    required items are a blocker on interviewing, not a nice-to-have."""
    return fetch_all(
        "select key, ord, label, why, required, captured, stage, stage_name, "
        "section, beliefs, distinct_beliefs, synthesised "
        "from ei.v_context_gaps where org_id = %s order by stage, ord",
        (org_id,),
    )


@app.put("/api/context")
def api_set_context(org_id: str, key: str, value: str, source: str = "client",
                    confidence: str = "medium", synthesis: bool = True):
    """Written from the console this is the SYNTHESIS — the agreed view, held by nobody
    in particular. Individual beliefs come from the audit and are never overwritten
    from here, because the divergence between them is the finding."""
    execute(
        "insert into ei.org_context (org_id, key, value, source, confidence, is_synthesis) "
        "values (%s,%s,%s,%s,%s,%s) "
        "on conflict (org_id, key, coalesce(held_by,'00000000-0000-0000-0000-000000000000'::uuid)) "
        "do update set value = excluded.value, source = excluded.source, "
        "confidence = excluded.confidence, is_synthesis = excluded.is_synthesis, "
        "captured_at = now()",
        (org_id, key, value, source, confidence, synthesis),
    )
    return {"ok": True}


@app.get("/api/departments")
def api_departments(org_id: str):
    return queries.departments(org_id)


@app.post("/api/departments")
def api_create_department(org_id: str, name: str):
    row = execute(
        "insert into ei.department (org_id, name) values (%s,%s) returning id, name",
        (org_id, name),
    )
    return row


@app.get("/api/actors")
def api_actors(org_id: str):
    return queries.actors(org_id)


@app.get("/api/map")
def api_map(org_id: str):
    return queries.map_json(org_id)


@app.get("/api/gaps")
def api_gaps(org_id: str, limit: int = 20):
    return queries.gaps(org_id, limit)


# ── the interview ──────────────────────────────────────────────────────────────

@app.post("/api/session")
def api_start_session(body: StartSession):
    actor = fetch_one(
        "select id from ei.actor where org_id = %s and lower(name) = lower(%s)",
        (body.org_id, body.subject_name),
    )
    if actor:
        actor_id = actor["id"]
        if body.department_id:
            execute("update ei.actor set department_id = %s where id = %s",
                    (body.department_id, actor_id))
    else:
        actor_id = execute(
            "insert into ei.actor (org_id, name, actor_kind, job_title, department_id) "
            "values (%s,%s,%s,%s,%s) returning id",
            (body.org_id, body.subject_name, body.subject_kind, body.job_title,
             body.department_id),
        )["id"]

    session = execute(
        "insert into ei.session (org_id, subject_role, department_id, question_count, "
        "calibration_result) values (%s,%s,%s,0,'not_run') returning id",
        (body.org_id, actor_id, body.department_id),
    )
    return {"session_id": session["id"], "actor_id": actor_id}


class Screener(BaseModel):
    subject_name: str
    produces: list[dict] = []       # [{name, receiver}]
    receives: list[dict] = []       # [{name, source, format}]
    systems: str | None = None
    most_problematic: str | None = None


@app.post("/api/session/{session_id}/screener")
def api_screener(session_id: str, body: Screener):
    """Deterministic scaffold. The screener answers are structural facts, not
    judgements, so they are written directly rather than through the agent."""
    from . import writers

    session = fetch_one("select id, org_id, mode from ei.session where id = %s", (session_id,))
    if not session:
        raise HTTPException(404, "unknown session")

    created = writers.build_from_screener(
        session["org_id"], session_id, body.subject_name,
        body.produces, body.receives, body.systems,
    )

    summary = [f"Screener for {body.subject_name}."]
    if body.produces:
        summary.append("I produce: " + "; ".join(
            f"{p.get('name')}" + (f" (goes to {p.get('receiver')})" if p.get("receiver") else "")
            for p in body.produces if p.get("name")))
    if body.receives:
        summary.append("I receive: " + "; ".join(
            f"{r.get('name')}" + (f" (from {r.get('source')})" if r.get("source") else "")
            + (f" [{r.get('format')}]" if r.get("format") else "")
            for r in body.receives if r.get("name")))
    if body.systems:
        summary.append(f"Systems I work in: {body.systems}")
    if body.most_problematic:
        summary.append(f"The one that goes wrong most often: {body.most_problematic}")

    execute(
        "insert into ei.session_message (session_id, role, content) values (%s,'user',%s)",
        (session_id, "\n".join(summary)),
    )
    return {"created": created}


@app.post("/api/session/{session_id}/message")
def api_message(session_id: str, body: Message):
    from .interview import turn  # imported late so the app boots without an API key

    session = fetch_one("select id, org_id, mode from ei.session where id = %s", (session_id,))
    if not session:
        raise HTTPException(404, "unknown session")

    if body.text.strip():
        execute(
            "insert into ei.session_message (session_id, role, content) values (%s,'user',%s)",
            (session_id, body.text),
        )

    transcript = fetch_all(
        "select role, content from ei.session_message where session_id = %s order by created_at",
        (session_id,),
    )
    if not transcript:
        transcript = [{"role": "user", "content":
                       "Begin the interview with the orientation question."}]

    try:
        question, tools = turn(session["org_id"], session_id, transcript)
    except Exception as exc:  # the page showed a blank question and hid the cause
        return {"question": "Something went wrong at my end — try sending that again.",
                "captured": [], "error": f"{type(exc).__name__}: {exc}"}

    execute(
        "insert into ei.session_message (session_id, role, content) values (%s,'assistant',%s)",
        (session_id, question),
    )
    execute(
        "update ei.session set question_count = question_count + 1 where id = %s", (session_id,)
    )
    out = {"question": question, "captured": tools}
    if session.get("mode") == "skeleton":
        from .interview import AUDIT_SCRIPT, audit_progress
        # progress through THIS conversation, measured against the script the agent is
        # actually working. Showing the company's cumulative context would tick stages
        # before the subject had said anything, which reads as broken.
        #
        # One source of truth with the agent's own checklist: this used to be a second,
        # looser calculation, so the bar and the agent could disagree about where the
        # interview had got to.
        done = audit_progress(session["org_id"], session_id)
        by_stage: dict[int, dict] = {}
        for stage, key, _q in AUDIT_SCRIPT:
            d = by_stage.setdefault(stage, {"stage": stage, "items": 0, "captured": 0})
            d["items"] += 1
            d["captured"] += int(done[key])
        out["stages"] = [
            {**d, "required_missing": d["items"] - d["captured"]}
            for d in sorted(by_stage.values(), key=lambda x: x["stage"])
        ]
    return out


@app.get("/api/session/{session_id}")
def api_session(session_id: str):
    s = queries.session_summary(session_id)
    if not s:
        raise HTTPException(404, "unknown session")
    s["transcript"] = fetch_all(
        "select role, content, created_at from ei.session_message "
        "where session_id = %s order by created_at",
        (session_id,),
    )
    return s


app.mount("/static", StaticFiles(directory=STATIC), name="static")
