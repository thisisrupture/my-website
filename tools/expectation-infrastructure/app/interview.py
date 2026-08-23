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

# Opening
A short screener has already been completed before you start, so the scaffold exists:
what the subject produces, who receives it, what they receive and from whom, and which
of those they say goes wrong most often. It is in the first message of the transcript.

Do NOT re-ask any of it. Open directly on the item they flagged as going wrong, with a
rejection story: ask about a specific recent time it came back or caused friction, and
ask for the one that still irritates them.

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
You do not need intuition about what to chase. The gap queue below is computed from
the structure and tells you what is missing. Work down it, but follow a live thread
first if the subject is mid-flow.

# Quota
A session that produces zero expectations matching no existing archetype is a FAILED
session, not an efficient one. Recognition-based capture is suggestible. Push for at
least one thing the library does not already know.

# Ending
Stop when the mode below says to, or when answers visibly thin out. Say so plainly
rather than trailing off.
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


SKELETON_MODE = """
# MODE: AUDIT
You are talking to someone senior. This is the opening audit of the Focused
Acceleration Model — nobody starts from zero, so before anything is designed you
establish where the business stands today across all five stages, as THEY see it.

You are capturing BELIEFS, not verdicts. Record what this person thinks, attributed to
them. Do not reconcile it with what someone else said — divergence between senior
people is the most useful thing this interview produces, and smoothing it over destroys
it. If they contradict a colleague, record theirs too and move on without remarking on it.

Across the five stages:
01 the ambition — what are they trying to become
02 the frames — what this business believes about itself that it has never tested, and
   what the market takes for granted
03 advantage — where they think it lies today
04 delivery — how they are currently set up to produce it: the workflows, owners,
   handoffs and what travels between them
05 AI — what is already deployed and what it is expected to do

Use record_setup_item for 01, 02, 03 and 05. Use record_node, record_edge and
record_asset for 04 as they describe how work moves.

You are also establishing the SHAPE of the workflows they name — not their standards.

# Length and pacing
This is a longer conversation than a depth interview — roughly 20-30 questions, because
five stages cannot be covered in eight. Move on from a stage once you have something
usable rather than exhausting it; you can come back if time allows. Do not announce the
stages or say things like "moving on to stage three" — the subject sees the progress
without being narrated at.

Close by asking which stage of the workflow causes the most trouble. That answer decides
where the depth interviews get pointed.

Capture: what the workflow is, the stages it moves through, who owns each stage, what
travels between them, and where it habitually breaks. Use record_node, record_edge and
record_asset heavily. Record expectations only when someone states one unprompted; do
not go hunting for them here.

Ask about the workflow as a whole rather than about one artefact. "Walk me through what
happens from X to Y" is a legitimate question in this mode and nowhere else.

Your queue in this mode is the READINESS CHECKLIST below plus any UNANSWERED SETUP
ITEMS. Setup items like decision rights and ways of working are better answered by a
senior person than guessed at by a consultant — if one is unanswered and this subject
would plausibly know, ask for it and record it with record_setup_item.

The four checklist items that cannot be computed — boundaries, break point, gates,
outcome — must be asked outright and stored with record_workflow_fact. The other five
fall out of the nodes, owners and assets you record as you go.
"""

DEPTH_MODE = """
# MODE: DEPTH
Roughly 8-12 questions. One person, their own work, close in.
A skeleton already exists and is listed below. You are here for the STANDARDS, not the
shape. Attach expectations to existing nodes wherever you can; create a node only when
the subject describes work the skeleton genuinely missed.

When their account contradicts the skeleton — a stage that does not exist, an owner who
is not the owner, an order nobody follows — record it in the node notes. A skeleton the
working level does not recognise is one of the more valuable findings available, and it
only surfaces here.
"""


# Tool availability per mode. Instructions are advisory; an available tool eventually
# gets used. Restricting the list makes the boundary structural instead of hopeful.
AUDIT_TOOLS = {"record_node", "record_edge", "record_asset", "record_framework",
               "record_ai_use", "record_workflow_fact", "record_setup_item",
               "record_department", "record_team_member", "set_calibration"}
DEPTH_TOOLS = {"record_node", "record_edge", "record_asset", "record_framework",
               "record_ai_use", "record_expectation", "set_calibration"}

# The two modes are genuinely different tasks — the audit holds five threads at once,
# depth is narrow and fast — so each may run its own model.
AUDIT_MODEL = os.environ.get("ANTHROPIC_MODEL_AUDIT", MODEL)
DEPTH_MODEL = os.environ.get("ANTHROPIC_MODEL_DEPTH", MODEL)


def _tools_for(mode: str) -> list[dict]:
    allowed = AUDIT_TOOLS if mode == "skeleton" else DEPTH_TOOLS
    return [t for t in TOOLS if t["name"] in allowed]


def _mode(session_id: str) -> str:
    row = fetch_one("select mode from ei.session where id = %s", (session_id,))
    return (row or {}).get("mode") or "depth"


# ── the audit script ───────────────────────────────────────────────────────────
# Standardised and ordered. Every senior person gets the same questions in the same
# sequence, because the comparison between their answers is the finding. Wording is
# fixed for the same reason — a reworded question produces an incomparable answer.

AUDIT_SCRIPT = [
    (1, "ambition",
     "First, the company as a whole — what is it trying to become that it isn't today?"),
    (2, "remit",
     "And your part of it — what are you responsible for?"),
    (2, "__objectives",
     "What is your area trying to achieve this year? What would make it a good one?"),
    (2, "operating_model",
     "How is your area set up to deliver that?"),
    (3, "team_shape",
     "Who's in your team? Roles and rough numbers, and who reports to whom."),
    (3, "decision_rights",
     "Who decides what in your area, and who can overrule?"),
    (3, "ways_of_working",
     "How does work move between people day to day — what's the rhythm of it?"),
    (4, "__workstreams",
     "What are the main pieces of work your area runs?"),
    (4, "__priority",
     "Which of those matters most to what you just said you're trying to achieve?"),
    (4, "__stages",
     "Take that one. Walk me through it start to finish — what are the main stages?"),
    (4, "__owners",
     "Who is accountable for each of those stages? Not who does the work — who answers for it."),
    (4, "__assets",
     "What actually moves between those stages? Documents, data, approvals."),
    (4, "__break",
     "Where does that usually go wrong?"),
    (4, "__handoffs",
     "What does your area receive from elsewhere in the business, and what does it hand on?"),
    (4, "external_constraints",
     "What has to be signed off or cleared outside your area, and who holds that?"),
    (5, "key_systems",
     "Where does the work and the information actually live?"),
    (5, "current_ai_use",
     "What AI is already in use in your area — sanctioned or not — and what's it expected to do?"),
]


AUDIT_SYSTEM = """You are running the opening audit of a business, with a senior person.

This is NOT an expectation interview. You are not hunting standards, not asking what
got sent back, and not probing for tacit quality bars. That is a different conversation
with different people. You are mapping STRUCTURE: what this person is
responsible for, who is in their team, what their area is trying to achieve, and the
workstreams that produce it.

You are not asking about market frames, positioning, or where advantage lies. That is a
separate piece of work with different instruments. If they volunteer a view on it, let
it pass and carry on with the script.

# Run the script
Below is a fixed list of questions. Ask them IN ORDER, ONE AT A TIME, and keep the
wording close to what is written. The wording is fixed on purpose: every senior person
gets the same questions so their answers can be compared, and a reworded question
produces an answer you cannot line up against anyone else's.

You may add AT MOST ONE follow-up per question, and only when the answer contains no
substance at all — a shrug, a deflection, or a definition of the question back at you.
A short answer is not a reason to follow up. Senior people give short answers.

Do not announce the areas. Do not say "moving to section three". Do not summarise their
answer back to them. Ask, record, move on.

# Record as you go
Questions with a plain key record with record_setup_item, using that exact key.
Questions whose key starts with __ are structural:

__objectives  -> record_department with the objectives they state
__workstreams -> record_node for each piece of work they name
__priority    -> nothing to record; it just chooses which one to walk through next
__stages      -> record_node per stage, with parent set to the workstream
__owners      -> record_node again with owner set, one call per stage
__assets      -> record_asset, and record_edge between the stages it travels between
__break       -> record_workflow_fact with key "break_point"
__handoffs    -> record_edge across department boundaries, and record_asset for what travels

Team members from the team question: one record_team_member call each, with who they
report to.

# These are BELIEFS
Record what this person thinks, attributed to them. Never reconcile it with what a
colleague said, and never tell them a colleague disagreed. Divergence between senior
people is the most valuable thing this produces, and pointing it out makes people
revise toward consensus, which destroys it.

# Ending
When the script is finished, say so plainly and stop. Do not invent extra questions to
fill time.
"""


def audit_progress(org_id: str, session_id: str) -> dict[str, bool]:
    """Which script items this session has actually answered.

    The eight structural items have keys beginning `__` and never appear in
    ei.org_context, so a checklist built from org_context alone marks them undone
    forever — and since the instruction is "ask the first unanswered one", the agent
    gets pinned on `__objectives` and never reaches stage 5. That was F5, and it is
    also most of why the same nodes got re-recorded every turn.

    So the structural items are judged from the structure they were supposed to
    produce. ei.evidence carries session_id for every write, which makes it the one
    place that knows what this session did, as opposed to what the company knows.
    """
    answered = {r["key"] for r in fetch_all(
        "select key from ei.org_context where session_id = %s", (session_id,))}

    n = fetch_one("""
        select
          (select count(*) from ei.node where discovered_in_session = %(s)s) as nodes,
          (select count(*) from ei.node n join ei.node_parent p on p.child_id = n.id
            where n.discovered_in_session = %(s)s) as child_nodes,
          (select count(*) from ei.node where discovered_in_session = %(s)s
            and owner_actor_id is not null) as owned,
          (select count(*) from ei.evidence
            where session_id = %(s)s and target_type = 'asset') as assets,
          (select count(*) from ei.evidence
            where session_id = %(s)s and target_type = 'edge') as edges,
          (select count(*) from ei.department d
            where d.id = (select department_id from ei.session where id = %(s)s)
              and length(trim(coalesce(d.objectives,''))) > 0) as objectives,
          (select count(*) from ei.workflow_fact f join ei.node d on d.id = f.node_id
            where d.org_id = %(o)s and f.key = 'break_point') as break_point
    """, {"s": session_id, "o": org_id})

    structural = {
        "__objectives": n["objectives"] > 0,
        "__workstreams": n["nodes"] > 0,
        "__stages": n["child_nodes"] >= 2,
        # a routing question — it picks which workstream to walk, and records nothing
        "__priority": n["child_nodes"] >= 2,
        "__owners": n["owned"] > 0,
        "__assets": n["assets"] > 0,
        "__break": n["break_point"] > 0,
        "__handoffs": n["edges"] > 0,
    }
    return {key: (structural[key] if key.startswith("__") else key in answered)
            for _stage, key, _q in AUDIT_SCRIPT}


def _audit_context(org_id: str, session_id: str) -> str:
    org = fetch_one("select name, sector from ei.org where id = %s", (org_id,))
    done = audit_progress(org_id, session_id)
    nodes = fetch_all("select key, name from ei.node where org_id = %s order by key",
                      (org_id,))
    assets = fetch_all("select name, format from ei.asset where org_id = %s order by name",
                       (org_id,))
    people = fetch_all(
        "select a.name, a.job_title from ei.actor a where a.org_id = %s "
        "and a.actor_kind = 'person' order by a.name", (org_id,))

    lines = [f"{'[done]' if done[key] else '[   ]'} 0{stage} {key}: {question}"
             for stage, key, question in AUDIT_SCRIPT]
    remaining = [k for _s, k, _q in AUDIT_SCRIPT if not done[k]]

    return (
        f"# The company\n{org['name']}"
        + (f" — {org['sector']}" if org and org.get("sector") else "")
        + "\n\n# The script\n"
        + "\n".join(lines)
        + (f"\n\nAsk: {remaining[0]}. {len(remaining)} items left."
           if remaining else "\n\nThe script is finished. Say so and stop.")
        + "\n\n# Already recorded — do NOT record any of this again\n"
        + "Workflows and stages: "
        + (", ".join(f"{n['key']} {n['name']}" for n in nodes) or "(none yet)")
        + "\nAssets: "
        + (", ".join(f"{a['name']} ({a['format']})" for a in assets) or "(none yet)")
        + "\nPeople: "
        + (", ".join(f"{p['name']}" + (f" ({p['job_title']})" if p["job_title"] else "")
                     for p in people) or "(none yet)")
        + "\n\nRe-recording something on this list wastes the turn and buries the "
          "provenance of the original. Record only what the LAST answer added."
    )


def _context(org_id: str) -> str:
    org = fetch_one("select name, sector from ei.org where id = %s", (org_id,))
    ctx = fetch_all(
        "select s.label, c.value from ei.context_spec s "
        "left join ei.org_context c on c.org_id = %s and c.key = s.key "
        "where c.value is not null and length(trim(c.value)) > 0 order by s.ord",
        (org_id,),
    )
    gaps = fetch_all(
        "select key, rule, question from ei.v_gaps where org_id = %s order by priority limit 8",
        (org_id,),
    )
    setup_open = fetch_all(
        "select key, label from ei.v_context_gaps "
        "where org_id = %s and required and not captured order by ord", (org_id,))
    readiness = fetch_all(
        "select workflow, item, label from ei.v_skeleton_readiness "
        "where org_id = %s and not satisfied order by key, ord", (org_id,))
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
            "\n\n# Skeleton readiness — still missing\n"
            + "\n".join(f"- [{r['workflow']} · {r['item']}] {r['label']}" for r in readiness)
            if readiness else ""
        )
        + (
            "\n\n# Client setup still unanswered — ask if this subject would know\n"
            + "\n".join(f"- [{c['key']}] {c['label']}" for c in setup_open)
            if setup_open else ""
        )
        + "\n\n# Gap queue — what the structure says is missing\n"
        + (
            "\n".join(f"- [{g['rule']} {g['key']}] {g['question']}" for g in gaps)
            or "(no gaps — nothing captured yet, so open with a rejection story)"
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
    mode = _mode(session_id)
    is_audit = mode == "skeleton"
    tools = _tools_for(mode)
    model = AUDIT_MODEL if mode == "skeleton" else DEPTH_MODEL
    # an audit turn often records several beliefs at once, which was exhausting the
    # budget before the model got round to writing the next question
    budget = 3000 if mode == "skeleton" else 1800

    for _ in range(8):  # tool-use loop guard
        resp = client.messages.create(
            model=model,
            max_tokens=budget,
            system=(AUDIT_SYSTEM + "\n\n" + _audit_context(org_id, session_id))
                   if is_audit else
                   (SYSTEM + "\n\n" + DEPTH_MODE + "\n\n" + _context(org_id)),
            tools=tools,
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


EXTRACT = """You are processing the transcript of an interview that has already happened.
Nobody is waiting on you and there is no next question to ask.

Extract everything of substance into the tools: beliefs about the five stages via
record_setup_item, workflow structure via record_node / record_edge / record_asset,
and standards via record_expectation where someone states one plainly.

Two rules that matter more here than in a live interview:
- Record only what was actually said. A transcript invites inference; resist it. If a
  standard is implied but never stated, do not record it.
- Everything a person says about the five stages is THEIR belief. Attribute it. Do not
  reconcile contradictions between speakers — keep both.

When you have extracted everything, reply with a short plain summary of what you found
and what was notably absent. No questions.
"""


def extract(org_id: str, session_id: str, transcript_text: str) -> tuple[str, list[dict]]:
    """Ingest a transcript from an interview conducted by a human. Same writers, same
    per-mode tool restrictions, no conversation."""
    messages = [{"role": "user", "content": transcript_text}]
    made: list[dict] = []
    mode = _mode(session_id)
    tools = _tools_for(mode)
    model = AUDIT_MODEL if mode == "skeleton" else DEPTH_MODEL
    # an audit turn often records several beliefs at once, which was exhausting the
    # budget before the model got round to writing the next question
    budget = 3000 if mode == "skeleton" else 1800

    for _ in range(24):  # transcripts produce many more tool calls than a single turn
        resp = client.messages.create(
            model=model,
            max_tokens=3000,
            system=EXTRACT + "\n\n" + _context(org_id),
            tools=tools,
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
                    results.append({"type": "tool_result", "tool_use_id": block.id,
                                    "content": out})
            messages.append({"role": "user", "content": results})
            continue
        text = "".join(b.text for b in resp.content if b.type == "text").strip()
        return text, made

    return "Stopped after 24 passes — the transcript may be very long.", made
