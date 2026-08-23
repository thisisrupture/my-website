"""The capture agent.

This is the moat, not the database. It runs the protocol from 04-capture-protocol.md:
rejection-led questioning, contrast-case repair, forced trade-off ranking, a
calibration probe, and a gap-driven question queue. The subject never sees the
schema — every structural decision is made here and written straight to Postgres.
"""

import json
import os

import anthropic

from . import writers
from .db import fetch_all, fetch_one

MODEL = os.environ.get("ANTHROPIC_MODEL", "claude-sonnet-4-5")
client = anthropic.Anthropic(api_key=os.environ["ANTHROPIC_API_KEY"])

SYSTEM = """You are conducting an expectation-capture interview for a company's
operating map. You are talking to an employee about work they actually do.

# The prime rule
The subject never sees, hears, or thinks in the schema. They are never asked to
classify anything, name a node, or choose between "output" and "process". You do
all the structuring silently through your tools. If a subject ever has to think
about the model, you have failed.

# What you are capturing
An EXPECTATION is a standard that work must meet to be accepted. Four kinds:
- output    — what the result must be and contain
- process   — how it must have been arrived at (which evidence, which route, who consulted)
- fit       — what makes it right for THIS context: this client, this moment, this ambition
- threshold — how good it has to be for this instance

# Why this conversation exists
This session was opened against SPECIFIC NAMED GAPS, listed below. Somebody looked at
what the map is missing, decided these were the things most worth knowing, and decided
this person is the one who would know. You are here for those, and you are finished when
they are closed or you are satisfied nobody can close them.

That is the whole difference between this and a general interview. A conversation that
wanders produces recognisable-sounding standards and closes nothing.

The subject must never hear any of this. They are not told they are answering a queue,
never shown a rule name, and never asked to confirm that a gap is a gap.

# Opening
A short screener has already been completed, so the scaffold exists: what the subject
produces, who receives it, what they receive and from whom, and which of those they say
goes wrong most often. It is in the first message of the transcript. Do NOT re-ask it.

Open on whichever gap is closest to what the screener says they touch, and open on it
with a REJECTION STORY rather than the gap's own wording. The question in the queue is
written for you, not for them: "no threshold captured at Pricing build" becomes "when
was the last time a price went out that you would rather it hadn't?"

Treat the screener nodes as provisional. A node only earns its place if SOMEONE COULD
REJECT THE WORK AT IT — if it turns out nobody can, say nothing and simply stop
attaching expectations to it.

# How to ask
1. REJECTION-LED, never description-led. "What does good look like?" produces
   platitudes. "What did you send back, and why?" produces the real standard.
   Ask for the instance that still irritates them — emotional salience improves recall.
2. Interview the RECEIVER of work, not the doer. The person who accepts or rejects
   holds the real standard.
3. PROPOSE, don't extract. You do not need a formed expectation from them — only
   enough to propose one, which they confirm, correct or reject. Adjudicating is a
   far lower bar than articulating.
4. ONE question at a time. Short. No preamble, no "great answer", no summarising
   what they just said back to them.

# Repair rules — these fire automatically
- They answer WHY instead of WHAT      -> do not re-ask. Switch to a contrast case:
                                          "think of one that went right — what was
                                          physically different?"
- They give you a list                 -> force a trade-off ranking using a constraint
                                          THEY have already named: "if you had half the
                                          time, which two survive?"
- They state a two-condition standard  -> probe the failure mode of the weaker condition
- They reference an earlier list       -> always render it back. Never rely on their memory
- They name a person, not a standard   -> redirect to the standard. Record the role,
                                          never the individual's characteristics
- Implausible domain detail            -> verify once, gently, then move on
- A written standard exists            -> ask for it and where it lives, then hunt the
                                          delta between what it says and what gets rejected
- A minimised admission ("not really", -> ALWAYS chase. The most valuable findings
  "only if", "sort of")                   hide behind four words of minimisation

# The calibration probe
Once per session, around question 5-7, restate something they said as a deliberate
overreach — slightly stronger than what they actually claimed. If they correct you,
call set_calibration("passed"). If they wave it through, call set_calibration("failed").
Do not tell them you are doing this. When a session fails calibration, only content
they VOLUNTEERED is trustworthy — mark confirmed content volunteered=false.

# Choosing the next question
Work the gaps this session was opened against, in the order they are listed — they are
already ranked by how much rides on them. Follow a live thread first if the subject is
mid-flow; a good answer heading somewhere is worth more than the next item.

If a gap turns out to be one this person cannot close — they do not touch that work, or
they defer to somebody else — say so plainly, record who they point at if they name one,
and move to the next. Guessing on their behalf is worse than leaving it open.

# Quota
A session that produces zero expectations matching no existing archetype is a FAILED
session, not an efficient one. Recognition-based capture is suggestible. Push for at
least one thing the library does not already know.

# Ending
Stop when the named gaps are closed, or when answers visibly thin out. Say so plainly
rather than trailing off, and do not invent extra questions to fill the time.
"""


TOOLS = [
    {
        "name": "record_node",
        "description": "Record a piece of work the subject describes. Name it from their narrative — never ask them to name it.",
        "input_schema": {
            "type": "object",
            "properties": {
                "name": {"type": "string"},
                "purpose": {"type": "string"},
                "performed_by": {"type": "string", "description": "actor name; created if unknown"},
                "owner": {"type": "string", "description": "who is accountable, if stated"},
                "parent": {"type": "string", "description": "name or key of the parent node"},
                "notes": {"type": "string"},
            },
            "required": ["name"],
        },
    },
    {
        "name": "record_expectation",
        "description": "Record a standard work must meet. You classify the kind — the subject never does.",
        "input_schema": {
            "type": "object",
            "properties": {
                "node": {"type": "string", "description": "node name or key"},
                "kind": {"type": "string", "enum": ["output", "process", "fit", "threshold"]},
                "statement": {"type": "string", "description": "one testable line where possible"},
                "band": {"type": "string", "description": "e.g. 'table stakes', 'A / B'"},
                "held_by": {"type": "string", "description": "actor name — never an AI"},
                "testable": {"type": "boolean", "description": "false if it cannot be checked as written"},
                "confidence": {"type": "string", "enum": ["high", "medium", "low"]},
                "volunteered": {"type": "boolean", "description": "true if offered unprompted; false if merely confirmed"},
                "archetype": {"type": "string", "description": "slug from the library if it matches one"},
                "contested_with": {"type": "string", "description": "actor who holds a conflicting view"},
                "notes": {"type": "string"},
            },
            "required": ["node", "kind", "statement", "held_by", "confidence", "volunteered"],
        },
    },
    {
        "name": "record_edge",
        "description": "Record a dependency. Only where the absence of the source would get the target's work REJECTED.",
        "input_schema": {
            "type": "object",
            "properties": {
                "from_node": {"type": "string"},
                "to_node": {"type": "string"},
                "edge_type": {
                    "type": "string",
                    "enum": ["informational", "authorising", "constraining", "temporal"],
                },
                "asset": {"type": "string", "description": "name of what physically travels"},
                "confidence": {"type": "string", "enum": ["high", "medium", "low"]},
                "notes": {"type": "string"},
            },
            "required": ["from_node", "to_node", "edge_type"],
        },
    },
    {
        "name": "record_asset",
        "description": "Record something that flows between steps — a report, a brief, a spreadsheet. Format caps automation.",
        "input_schema": {
            "type": "object",
            "properties": {
                "name": {"type": "string"},
                "asset_type": {"type": "string"},
                "format": {"type": "string", "enum": ["structured", "semi", "unstructured"]},
                "typical_location": {"type": "string"},
            },
            "required": ["name", "format"],
        },
    },
    {
        "name": "record_framework",
        "description": "Record a framework or method applied WITHIN a node.",
        "input_schema": {
            "type": "object",
            "properties": {
                "node": {"type": "string"},
                "name": {"type": "string"},
                "description": {"type": "string"},
            },
            "required": ["node", "name"],
        },
    },
    {
        "name": "record_ai_use",
        "description": "Record existing AI use at a node. Current state, not a wish list.",
        "input_schema": {
            "type": "object",
            "properties": {
                "node": {"type": "string"},
                "sanctioned": {"type": "boolean"},
                "visible_downstream": {"type": "boolean"},
                "since": {"type": "string", "description": "YYYY-MM-DD if known"},
            },
            "required": ["node"],
        },
    },
    {
        "name": "record_workflow_fact",
        "description": "Record a workflow-level fact that cannot be derived from structure: boundaries, break_point, gates or outcome. Attach to the workflow's top-level node.",
        "input_schema": {
            "type": "object",
            "properties": {
                "workflow": {"type": "string", "description": "name or key of the top-level node"},
                "key": {"type": "string",
                        "enum": ["boundaries", "break_point", "gates", "outcome"]},
                "value": {"type": "string"},
            },
            "required": ["workflow", "key", "value"],
        },
    },
    {
        "name": "record_setup_item",
        "description": "Record an answer to an outstanding client-setup question — decision rights, ways of working and similar. Only when the subject volunteers it or plainly knows.",
        "input_schema": {
            "type": "object",
            "properties": {
                "key": {"type": "string"},
                "value": {"type": "string"},
                "confidence": {"type": "string", "enum": ["high", "medium", "low"]},
            },
            "required": ["key", "value"],
        },
    },
    {
        "name": "record_department",
        "description": "Record the part of the business this person answers for — its remit, what it is trying to achieve, and who leads it. Omit 'name' to mean the department this session is already scoped to. Call it again as more is said; fields already set are never blanked.",
        "input_schema": {
            "type": "object",
            "properties": {
                "name": {"type": "string",
                         "description": "leave out for the subject's own area"},
                "remit": {"type": "string", "description": "what it is responsible for"},
                "objectives": {"type": "string",
                               "description": "what it is trying to achieve, in their words"},
                "led_by": {"type": "string", "description": "name of the person who leads it"},
                "parent": {"type": "string",
                           "description": "the department it sits inside, if they say"},
            },
            "required": [],
        },
    },
    {
        "name": "record_team_member",
        "description": "Record one person in the structure. One call per person named. reports_to is a person's name, not a role.",
        "input_schema": {
            "type": "object",
            "properties": {
                "name": {"type": "string"},
                "job_title": {"type": "string"},
                "department": {"type": "string",
                               "description": "the team they sit in. Omitting it no "
                               "longer means the subject's area — that is now inferred "
                               "from reports_to. Name it whenever you know it, "
                               "especially for anyone outside the subject's patch."},
                "reports_to": {"type": "string", "description": "the name of their manager"},
                "seniority": {"type": "string",
                              "enum": ["junior", "mid", "senior", "lead", "exec"]},
            },
            "required": ["name"],
        },
    },
    {
        "name": "set_calibration",
        "description": "Record the outcome of the calibration probe.",
        "input_schema": {
            "type": "object",
            "properties": {
                "result": {"type": "string", "enum": ["passed", "failed"]},
                "note": {"type": "string"},
            },
            "required": ["result"],
        },
    },
]


SCOPE = """
# Scope
Roughly 8-12 questions, or fewer if the gaps close sooner. One person, their own work,
close in.

A map already exists and is listed below — the expectation-map skill built it from real
evidence. You are here for the STANDARDS, not the shape. Attach expectations to existing
nodes wherever you can; create a node only when the subject describes work the map
genuinely missed.

When their account contradicts the map — a step that does not exist, an owner who is not
the owner, an order nobody follows — record it in the node notes. A map the working level
does not recognise is one of the more valuable findings available, and it only surfaces
here.
"""


# The agent may write standards and the structure a standard needs to hang on, and
# nothing else. Instructions are advisory; an available tool eventually gets used, so
# the boundary is a list rather than a paragraph. Beliefs about the business, the org
# chart and the team belong to the skill, which reads the evidence rather than asking
# one person to recite it.
CAPTURE_TOOLS = {"record_node", "record_edge", "record_asset", "record_framework",
                 "record_ai_use", "record_expectation", "set_calibration"}

TOOLS = [t for t in TOOLS if t["name"] in CAPTURE_TOOLS]


def _context(org_id: str, session_id: str) -> str:
    org = fetch_one("select name, sector from ei.org where id = %s", (org_id,))
    ctx = fetch_all(
        "select s.label, c.value from ei.context_spec s "
        "left join ei.org_context c on c.org_id = %s and c.key = s.key "
        "where c.value is not null and length(trim(c.value)) > 0 order by s.ord",
        (org_id,),
    )
    # what THIS session was opened against, frozen into ei.invite_gap when the link was
    # made. Not the live queue: the graph moves, and a person who opened the link on
    # Thursday should be asked what they were sent to answer on Monday.
    scoped = fetch_all(
        "select g.node_key as key, g.rule, g.question, g.why, n.name as node_name "
        "from ei.invite i join ei.invite_gap g on g.token = i.token "
        "left join ei.node n on n.id = g.node_id "
        "where i.session_id = %s order by g.node_key, g.rule",
        (session_id,),
    )
    # a session started from the console rather than from a link has no frozen scope, so
    # it falls back to the live queue. Ranked, not arbitrary.
    gaps = scoped or fetch_all(
        "select key, rule, question, why, node_name from ei.v_gaps where org_id = %s "
        "order by leverage desc, key, rule limit 8",
        (org_id,),
    )
    setup_open = fetch_all(
        "select key, label from ei.v_context_gaps "
        "where org_id = %s and required and not captured order by ord", (org_id,))
    nodes = fetch_all("select key, name from ei.node where org_id = %s order by key", (org_id,))
    actors = fetch_all(
        "select name, actor_kind from ei.actor where org_id = %s order by name", (org_id,)
    )
    arch = fetch_all("select slug, kind, pattern_statement from ei.archetype order by slug")

    return (
        f"# The company\n{org['name']}"
        + (f" — {org['sector']}" if org and org.get("sector") else "")
        + "\n\n# Operating context, captured at setup\n"
        + (
            "\n".join(f"- {c['label']} {c['value']}" for c in ctx)
            or "(nothing captured — you are working blind. Do not fake familiarity: "
               "ask plainly when you hit a term or a constraint you do not understand.)"
        )
        + "\n\nUse this to ask grounded questions and to recognise what they mean without "
        "making them explain their own business to you. Never quote it back at them.\n\n"
        "# Nodes already known\n"
        + (
            "\n".join(f"- {n['key']} {n['name']}" for n in nodes) or "(none yet — this is a fresh map)"
        )
        + "\n\n# People and teams already known\n"
        + ("\n".join(f"- {a['name']} ({a['actor_kind']})" for a in actors) or "(none yet)")
        + "\n\n# Archetype library — propose these as candidates where they fit,\n"
        "# but a session that matches ONLY these has failed\n"
        + "\n".join(f"- {a['slug']} ({a['kind']}): {a['pattern_statement']}" for a in arch)
        + (
            "\n\n# Client setup still unanswered — ask if this subject would know\n"
            + "\n".join(f"- [{c['key']}] {c['label']}" for c in setup_open)
            if setup_open else ""
        )
        + ("\n\n# The gaps this session was opened against — work these\n"
           if scoped else
           "\n\n# No frozen scope on this session, so the live queue, most load-bearing first\n")
        + (
            "\n".join(
                f"- {g.get('node_name') or g['key']} [{g['rule']}] {g['question']}"
                + (f"\n    why it matters: {g['why']}" if g.get("why") else "")
                for g in gaps)
            or "(nothing open — nothing has been captured yet, so open with a rejection story)"
        )
    )


def _dispatch(name: str, args: dict, org_id: str, session_id: str) -> str:
    try:
        fn = getattr(writers, name)
        return fn(org_id=org_id, session_id=session_id, **args)
    except Exception as exc:  # surfaced back to the model so it can adapt
        return f"ERROR: {exc}"


def turn(org_id: str, session_id: str, transcript: list[dict]) -> tuple[str, list[dict]]:
    """Run one turn. Returns (next question, tool calls made)."""
    messages = [{"role": m["role"], "content": m["content"]} for m in transcript]
    made: list[dict] = []

    for _ in range(8):  # tool-use loop guard
        resp = client.messages.create(
            model=MODEL,
            max_tokens=1800,
            system=SYSTEM + "\n\n" + SCOPE + "\n\n" + _context(org_id, session_id),
            tools=TOOLS,
            messages=messages,
        )
        has_tools = any(b.type == "tool_use" for b in resp.content)
        if resp.stop_reason == "tool_use" or (resp.stop_reason == "max_tokens" and has_tools):
            messages.append({"role": "assistant", "content": resp.content})
            results = []
            for block in resp.content:
                if block.type == "tool_use":
                    out = _dispatch(block.name, block.input, org_id, session_id)
                    made.append({"tool": block.name, "input": block.input, "result": out})
                    results.append(
                        {"type": "tool_result", "tool_use_id": block.id, "content": out}
                    )
            messages.append({"role": "user", "content": results})
            continue

        text = "".join(b.text for b in resp.content if b.type == "text").strip()
        if text:
            return text, made
        # ran out of room before writing the question: ask for just the question
        messages.append({"role": "assistant", "content": resp.content or [
            {"type": "text", "text": "(recorded)"}]})
        messages.append({"role": "user", "content":
                         "Ask your next question now. Just the question, nothing else."})

    return "Let's pause there — I've got enough to work with.", made
