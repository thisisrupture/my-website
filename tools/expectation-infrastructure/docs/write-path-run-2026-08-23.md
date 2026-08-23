# The write path, exercised and repaired — 23 Aug 2026

## How it was run

Neither the cloud session nor the desktop Linux VM can open a socket to
`aws-0-eu-west-2.pooler.supabase.com:5432` — egress is blocked in both — and the
`.venv` in the project folder is a macOS venv whose interpreter does not exist inside
the VM. So the app could not be pointed at the real database from here.

Instead the whole `ei` schema was dumped out of Supabase over the MCP connection and
loaded into a throwaway Postgres 16. The app ran unmodified against that replica: same
`app/writers.py`, same `ei.record_*` functions, same triggers and views. Two artefacts
came out of it and are now in the repo:

- **`db/schema.sql`** — the whole contract in one file, loads clean from
  scratch, and lets the app run locally without touching Supabase.
- **`db/dump_schema.sh`** — regenerates it after a migration.
- **`tests/drive_audit.py`** — the end-to-end driver that found all eight.
- **`tests/check.py`** — 22 checks covering F1–F8. Seconds, no Anthropic calls. This is the
  loop to run after touching the write path.

An audit interview was then driven end to end — real HTTP, real Anthropic calls, a
simulated Commercial Director at a fictional logistics firm answering the agent.
**19 turns, ~200 tool calls, zero server errors.** The rewiring worked. What it exposed
is below, along with what was done about it.

## The invariants held before any of this, and still do

| invariant | result |
|---|---|
| an AI actor may not hold an expectation | refused by `record_expectation`, **and** by the `enforce_human_holder` trigger on a raw INSERT |
| consensus recomputes on the table | `single` → `medium` → `high` as the second and third holders arrive |
| a belief never overwrites another holder's | both kept, and the function tells the agent not to raise the discrepancy |
| an external actor stays out of the structure | recorded, `department_id` left null — though see F1 |
| names resolve the same way everywhere | one resolver, used by every caller |

## What the run found, and what was done

### F1 — orgs created in the console had no domain, silently disabling the external rule

`POST /api/orgs` did a raw `insert into ei.org` and never called `ei.create_org`, so no
`ei.org_domain` row was written. `create_org` refuses a domainless org on purpose; the
console route walked around the check. Consequences, all silent: every external person
was recorded as an employee (Sara Nkemdirim, a solicitor at Halberd LLP, was placed in
the client's org chart), and `resolve_org` could never match the org by domain, so the
sweep skill might create a second org for the same client.

**Fixed.** The route takes `domains`, calls `ei.create_org`, and refuses with a usable
message rather than a 500. The console form asks for domains and explains why. App-only
— no migration. Both existing orgs on Supabase already had a domain, so nothing needed
backfilling.

### F2 — `ei.actor_id` turned any string the agent passed into a person

Find-or-create keyed on the exact name with no shape check, so descriptive text became
actor rows: `Subject`, `Subject (acknowledges this as personal failure)`,
`No clear owner`, `Nobody clearly accountable`, `Dan Whitcombe and BDM`. 28 actors for a
team of about 15. `ei.dept_id` had the same shape and produced 11 departments from 3.

The worst of them was `No clear owner`. An unowned node is a **finding**; recording it
as a person who owns it meant `v_gaps.no_owner` could never fire on it.

**Fixed** — migration `ei_name_guard_f2`. `ei.clean_name` rejects a string that is not
plausibly a name; `ei.actor_ref` is the optional-reference resolver every `record_*`
function now routes through. Three decisions worth knowing:

- **`Dan Whitcombe and BDM` resolves to nobody, not to Dan.** Shared accountability *is*
  the absence of an owner, so it should reach the gap view rather than be quietly
  narrowed to one name.
- **`Subject` resolves to the session's subject.** The agent writes it constantly
  because that is how the transcript reads to it.
- **`record_expectation` now refuses an unattributable standard** and tells the agent to
  ask whose it is. A belief with no holder cannot diverge from anything, and divergence
  is the product.

The guard sits at the resolver rather than in the prompt, because an available tool
eventually gets used with whatever string the model has to hand.

### F3 — the same person stored twice under a short and a full name

`Priya` / `Priya Raman`, `Dan` / `Dan Whitcombe`, `Tom` / `Tom Okafor`, created a few
turns apart as the subject moved from first names to full names. Two rows for one person
means `count(distinct held_by)` overcounts and the consensus trigger reports agreement
between somebody and themselves. Fake divergence is worse than none.

**Fixed** — migration `ei_one_person_one_row_f3`. Matching is on whole tokens, never
substrings, so `Sam` finds `Sam Fletcher` and leaves `Samantha Roe` alone. A genuinely
ambiguous first name is refused rather than guessed:

    "Sam" is ambiguous here — could be Sam Fletcher, Sam Okoye. Use the full name.

That reaches the agent as a tool error, so it asks. Also added `ei.merge_actors` and
`ei.v_actor_duplicates` for data predating the fix — proved on the test data, where
seeding a belief onto a duplicate pushed a node to 4 distinct holders and the merge
dropped it back to 3. Your real database is clean; there is nothing to backfill. The
duplicates view also surfaces junk names, so it is a review queue, not something to
automate over.

### F4 — Helen Voss, the CEO, was filed under Commercial

`ei.dept_id` fell back to the session's department whenever none was named, so anyone
mentioned in passing was absorbed into the interviewee's team. Right for the subject's
own reports, wrong for everyone else, and the function could not tell an omission from a
fact — silence was being read as evidence.

**Fixed** — migration `ei_department_from_reporting_line_f4`. The reporting line
distinguishes them: report into this area and you are in it; report elsewhere or to
nobody named and you are not placed at all. Helen now comes back with *"no department
recorded, so they are not placed in the structure yet"* — a gap the console can show
rather than a wrong fact it cannot. `record_node` keeps the session fallback: work
described in a scoped interview really does belong to that scope.

### F5 — the audit script could never reach stage 5

The eight structural script items have keys beginning `__` and never land in
`ei.org_context`. The checklist was built from that table alone, so those items were
marked undone forever — and since the instruction is "ask the first unanswered one", the
agent was pinned on `__objectives` from question 3 and could not legitimately advance.
It only got as far as it did by ignoring its own checklist and following the live thread.

**Fixed** — app-only. `audit_progress()` judges the structural items from the structure
they were meant to produce. `ei.evidence` carries `session_id` on every write, which
makes it the one table that knows what *this session* did as opposed to what the company
knows. The console's parallel stage calculation now reads the same function; the two
could previously disagree about where an interview had got to.

### F6 — 158 evidence rows for about 35 objects, every one of them empty

`attach_evidence` wrote a row whenever a session was passed, even with no source type,
ref or excerpt. Each re-assertion laid down another indistinguishable row; nodes
averaged 6.2 each.

Those session-only rows are not worthless — for edges and assets they are the only
record of which session produced them, and `audit_progress` reads them. So the fix was
to write each one once, not to stop writing them.

**Fixed** — migration `ei_evidence_one_per_source_f6`. A unique index, not a check in the
function, for the same reason everything else moved down: both the app and the sweep
skill write. 161 rows collapsed to 42 — exactly one per object.

### F7 — `v_stage_readiness` returned seven rows for five stages

Not a grouping bug. `context_spec.stage_name` was carrying two different things: the
Focused Acceleration Model stage for some rows and the audit's own section heading for
others. `Your area` and `Your team` were splitting stages 2 and 3 — while the console,
which breaks headings only on stage *number*, never displayed them at all.

**Fixed** — migration `ei_stage_and_section_f7`. Separate `stage` and `section` columns.
The view returns five rows and the console gets its two lost headings back.

### F8 — malformed tool calls, working as designed

The model occasionally emits a tool call missing required arguments. `_dispatch` catches
it, returns the `TypeError` to the model, and the model retries correctly. No change
made; three checks added so it stays that way.

## The same interview, after

A fresh audit run against the repaired write path, same simulated subject:

| | before | after |
|---|---|---|
| script completion | stuck at `1/1 2/3 2/3 4/8 0/2` after 19 turns | **`1/1 3/3 3/3 8/8 2/2`** — finished |
| actors | 28, over half of them not people | 26, every one a named person |
| junk actors | `No clear owner`, `Subject`, `Dan Whitcombe and BDM`, 9 more | none |
| duplicate identities | `Priya`/`Priya Raman`, `Dan`/`Dan Whitcombe`, `Tom`/`Tom Okafor` | none |
| org chart | three leads reporting to a phantom called `Subject` | every person traces to Alex Mercer → Helen Voss |
| departments | 11, from 3 seeded | 8 |
| evidence rows | 158 for ~35 objects | 37 for ~48 objects |
| CEO's department | Commercial (wrong) | null, and flagged as unplaced |

The agent closed with *"The script is complete. There are no further questions."*

## Still open

- **An external firm named without an email still gets in as a department.** Sara
  Nkemdirim came back with `Halberd LLP` as her department, because F1's external
  detection needs an email address and the subject never gave one. The
  `(external)` marker is caught; a bare firm name is not, and cannot safely be —
  a client's subsidiary looks identical.
- **The agent kept recording after announcing the script was complete.** Harmless
  (`record_setup_item` overwrites the same row and F6 stops the evidence bloat) and
  partly an artefact of the test driver forcing more turns. A "record nothing further
  once the script is finished" guard would be cheap.
- **A depth-mode interview has still not been run end to end.** `record_expectation` is
  correctly absent from `AUDIT_TOOLS`, so the skeleton run produces no expectations; it
  was tested directly instead.
