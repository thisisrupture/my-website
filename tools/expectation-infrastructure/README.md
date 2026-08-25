# Expectation Infrastructure — MVP

An interview agent that captures a company's expectations through conversation, writes
them straight to Postgres, and renders the resulting map. One FastAPI app serving both
the API and the front end from a single origin.

**Two sides.** `/console` is yours, behind Basic auth: the window onto what the
expectation-map skill has built, and the means of closing what it could not reach.
`/i/{token}` is theirs — one link, one person, scoped to specific gaps and nothing else.

`docs/app-purpose-and-shape.md` is what to read first. It settles what this application
is for, and it reverses the assumption the earlier build rested on.

---

## Layout

```
app/                 the FastAPI app — see app/__init__.py for what each module owns
static/              the front end. No build step; the app serves these directly
db/
  schema.sql         the whole ei schema in one file. Generated — do not hand-edit
  migrations/        what has been applied to Supabase, in order
  dump_schema.sh     regenerates schema.sql after a migration
  export-functions.sql   dumps the live write path from the Supabase SQL editor
  README.md          the migration log, and why the invariants live in Postgres
skill/               the expectation-map skill's source. The installed copy is a build
                     artefact of this folder — see skill/README.md for why it lives here
tests/
  check.py           fast checks over the write path. Seconds, no Anthropic calls
  check_skill_sql.py plans every SQL snippet in skill/ against the schema
docs/                findings from runs worth keeping
render.yaml          the deploy. Secrets are set in Render's Environment tab, never here
```

The database is the other half of this repo. `db/README.md` explains why the write path
lives in Postgres rather than in `app/writers.py`, and it is the thing to read before
changing anything that writes.

The skill is the third. `skill/` holds the source of `/expectation-map`, which writes the
graph this app reads. It is version-controlled here because the two drifted apart in a
day when they weren't — `skill/README.md` has the story and
`tests/check_skill_sql.py` is what stops it happening again.

---

## Setup — about fifteen minutes

### 1. Two keys

**`DATABASE_URL`** — Supabase → project **Rupture Tools** → Settings → Database →
Connection string → **URI**, and choose the **session pooler** option, not the direct
connection. Render opens and closes connections in a way that will exhaust the direct
limit. The string contains the database password, so it goes in Render's environment
tab and nowhere else.

**`ANTHROPIC_API_KEY`** — console.anthropic.com → API keys. Worth creating a fresh key
scoped to this app so it can be revoked without affecting anything else.

**`ANTHROPIC_MODEL`** — check the current model ids before setting this. The default in
the code is a guess and should be replaced with whatever you actually want running the
interview.

### 2. Run it locally first

```bash
cp .env.example .env        # then fill in the two keys
pip install -r requirements.txt
set -a && source .env && set +a
uvicorn app.main:app --reload
```

Open http://localhost:8000. If `/healthz` returns `{"ok": true}`, the database
connection is good.

### 3. Deploy

This tool lives at `tools/expectation-infrastructure` inside the **`thisisrupture/my-website`**
repository, alongside `tools/sameness-index`. One repo, several deployments: Cloudflare
Pages builds the Astro site at the root and ignores `tools/`; each Render service builds
one folder under `tools/` and ignores everything else.

The service is created by hand in the dashboard, not from a blueprint — New → Web
Service, point it at `my-website`, branch `main`, and **set Root Directory to
`tools/expectation-infrastructure`**. Without that it will try to build the website.
Build command `pip install -r requirements.txt`, start command
`uvicorn app.main:app --host 0.0.0.0 --port $PORT`, health check `/healthz`.

`render.yaml` in this folder records what those settings should be. The five secrets are
`sync: false` and go in the Environment tab; nothing in the repo ever holds a value.
Pushing to `main` auto-deploys, but only when something under this folder changed.

---

## What it does

### The interview (`app/interview.py`)

This is the moat, not the database. The system prompt encodes the protocol:

- **Rejection-led.** "What did you send back, and why?" not "what does good look like?"
- **The subject never sees the schema.** They are never asked to classify anything or
  name a step. Every structural decision is made by the agent through its tools.
- **Repair rules fire automatically** — a *why* answer triggers a contrast case, a list
  triggers a forced trade-off ranking under a constraint they named themselves, a
  minimised admission ("not really", "only if") always gets chased.
- **Calibration probe.** Once per session the agent deliberately overstates something.
  Corrected → the session's confirmations are trustworthy. Waved through → only
  volunteered content survives.
- **Opens on a named gap.** A session started from a link is scoped to specific gaps,
  frozen into `ei.invite_gap` when the link was made. The agent works those; a session
  with no link falls back to the live queue, most load-bearing first. The subject never
  hears any of it — the queue's wording is for the agent, and the question they get is a
  rejection story.
- **Quota.** A session producing zero expectations outside the archetype library is a
  failed session, not an efficient one.

### The writers (`app/writers.py`)

Seven tools: `record_node`, `record_expectation`, `record_edge`, `record_asset`,
`record_framework`, `record_ai_use`, `set_calibration`. Actors and assets are created on
first mention. Consensus is recomputed after every expectation — computed, never typed,
and never averaged, because a lone high-confidence holder is the excellence layer rather
than weak data.

`held_by` may never be an AI actor. The writer checks it and a database trigger backs it
up. AI performs, humans hold.

### The console (`static/console.html`)

Four sections. **Map** is the canvas below, embedded. **Gaps** is the queue grouped by
node — a node's four unknowns are one conversation, not four — ranked by leverage with
the components shown, each naming who would know. **Ask** turns a selection into either
a scoped link or a question list for a call you run yourself. **Sources** is every row's
evidence, with hand corrections visible as corrections.

The client record — operating context, departments, people, sessions, deletion — sits
behind a button rather than taking one of the four. It is configuration, not a window
onto the graph.

### The map (`static/map.html`)

One canvas, three lenses. **Expectations** is the default: every node against the four
kinds, holder shown, contested cells flagged, because the expectation set is the asset
and this is the lens that shows thinness at a glance. **Structure** is the composition
tree. **Dependencies** is the edge graph with cross-branch edges drawn heavy — an edge
between two branches that share no parent below the top is the coordination cost nobody
owns.

Any workflow can be pulled out and read in dependency order, as an artefact a client can
point at and argue with. That is a reading of the graph, not a competing structure, and
scoped to one workflow the claim about order is local and defensible. There is no linear
process view and there must not be: `01-the-model.md` §1 rejects process maps on
principle.

`?embed=1` strips the page's own header and stats, which is how the console embeds it.

---

## Honesty about state

**Verified.** The schema loads clean into an empty Postgres and the app boots and serves
against it. The write path's five invariants are tested directly and hold, and
`tests/check.py` — 41 checks, seconds, no Anthropic calls — passes in full. The eight
defects the first end-to-end run exposed are covered there; the story is in
`docs/write-path-run-2026-08-23.md`.

An audit interview was driven end to end on 23 August and completed its script. That
script has since been removed (`docs/app-purpose-and-shape.md`) — the expectation-map
skill establishes structure from real evidence, so a general structural audit run by the
application is the wrong instrument at the wrong time. The run is still worth reading for
the defects it found, not for the instrument it exercised.

The four sections and the three lenses have been driven in a real browser against a
local replica — every tab, both Ask routes, the workflow pull-out, light and dark — with
no console or page errors.

**Not verified.** An interview has never been run end to end against a named gap with a
live model, so `record_expectation` and the archetype quota have only been exercised by
direct calls, not by the agent in conversation. Nothing has been deployed to Render yet.

**Most likely failures**, in order: the model id in `ANTHROPIC_MODEL` being wrong; the
direct-connection Postgres URI being used instead of the session pooler; an unquoted
`DATABASE_URL` containing `&`, which makes `set -a; . ./.env` background half the line so
the app reports the variable unset; and the agent referring to a node under a slightly
different name than it recorded, which raises `unknown node` and is surfaced back to the
model to retry.

---

## Deliberately not built

- **The derivation layer.** Autonomy grades and human-call conditions are still authored
  by hand and flagged `computed = false` in `ei.derived_draft`. Writing the rules is
  Phase 5 and must happen before it is coded, or guesses get baked in and nobody
  remembers they were guesses.
- **Archetype matching by embedding.** Needs a library, which needs Phase 3.
- **Retrieval scope and eval-set exports.** Downstream of derivation.
- **Real auth.** The console is behind Basic auth and an interview is reached through a
  single-use token link, which is enough to keep employees out of the console and away
  from each other's clients. It is not enough to stop anyone who has a link from sharing
  it. Fine for a client who knows that; not fine indefinitely.
