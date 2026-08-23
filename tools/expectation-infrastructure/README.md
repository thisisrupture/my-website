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
tests/
  check.py           fast checks over the write path. Seconds, no Anthropic calls
docs/                findings from runs worth keeping
render.yaml          the deploy. Secrets are set in Render's Environment tab, never here
```

The database is the other half of this repo. `db/README.md` explains why the write path
lives in Postgres rather than in `app/writers.py`, and it is the thing to read before
changing anything that writes.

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
- **Gap-driven questioning.** Each turn injects the live output of `ei.v_gaps`, so the
  structure decides what to ask next rather than the agent's intuition.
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

### The map (`static/map.html`)

Layered auto-layout, so it handles any node count rather than the hand-positioned row of
the first prototype. Composition drawn as hairlines, dependencies as coloured arrows by
type. Panels for the gap queue, depth by scope, and discovery.

---

## Honesty about state

**Verified.** The schema loads clean into an empty Postgres and the app boots and serves
against it. The write path's five invariants are tested directly and hold, and
`tests/check.py` — 20 checks, seconds, no Anthropic calls — passes in full. The eight
defects the first end-to-end run exposed are covered there; the story is in
`docs/write-path-run-2026-08-23.md`.

An audit interview was driven end to end on 23 August and completed its script. That
script has since been removed (`docs/app-purpose-and-shape.md`) — the expectation-map
skill establishes structure from real evidence, so a general structural audit run by the
application is the wrong instrument at the wrong time. The run is still worth reading for
the defects it found, not for the instrument it exercised.

**Not verified.** An interview has never been run end to end against a named gap, so
`record_expectation` and the archetype quota have only been exercised by direct calls,
not by the agent in conversation. Nothing has been deployed to Render yet.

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
