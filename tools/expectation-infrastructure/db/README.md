# Migrations

Applied to Supabase project **Rupture Tools** (`upflzhglbfkslwysopll`), schema `ei`.
They are recorded there too — this folder is the readable copy.

| date | name | what it does |
|---|---|---|
| 2026-08-22 | `ei_org_identity_and_provenance` | `org_domain`, `house_domain`, `actor.email`, provenance columns on `evidence` |
| 2026-08-22 | `ei_org_resolution_functions` | `resolve_org`, `create_org`, `add_org_domain`, `is_external_email` |
| 2026-08-22 | `ei_consensus_trigger` | consensus recomputes on the table, not in the app |
| 2026-08-22 | `ei_resolvers` | `node_id`, `actor_id`, `asset_id`, `dept_id`, `attach_evidence` |
| 2026-08-22 | `ei_record_functions` | `record_node`, `record_edge`, `record_asset`, `record_framework`, `record_ai_use`, `record_expectation`, `record_workflow_fact` |
| 2026-08-22 | `ei_record_beliefs_and_structure` | `record_setup_item`, `record_department`, `record_team_member` |
| 2026-08-22 | `ei_external_actors_stay_out_of_structure` | an external person is recorded but not placed in the client's org chart |
| 2026-08-22 | `ei_evidence_context_target` | evidence can target a belief, not just a node |
| 2026-08-23 | `ei_name_guard_f2` | `clean_name`, `clean_dept_name`, `actor_ref` — descriptive text stops becoming people and departments |
| 2026-08-23 | `ei_one_person_one_row_f3` | short and full forms of a name resolve to one actor; `merge_actors`, `v_actor_duplicates` |
| 2026-08-23 | `ei_department_from_reporting_line_f4` | a person's department is inferred from who they report to, never from silence |
| 2026-08-23 | `ei_evidence_one_per_source_f6` | unique index: re-asserting the same fact is not a second piece of evidence |
| 2026-08-23 | `ei_stage_and_section_f7` | `context_spec.section` split out of `stage_name`, so one row per stage |
| 2026-08-23 | `ei_remove_audit_mode` | the audit script and skeleton mode go: `skeleton_spec`, `node.in_skeleton`, both skeleton views, `mode` on `session` and `invite` |
| 2026-08-23 | `ei_gaps_by_leverage` | `v_node_leverage`, `who_would_know`; `v_gaps` loses `priority` and ranks on structure |
| 2026-08-23 | `ei_invite_scoped_to_gaps` | `invite_gap`, `v_invite_scope`; `invite.scope_note` goes |
| 2026-08-23 | `ei_sources` | `v_sources` — every row's evidence, with hand corrections visible as corrections |
| 2026-08-23 | `ei_org_recording_tag` | `org.recording_tag`, unique — recordings carry no domain, so the title is the handle |
| 2026-08-25 | `ei_arbiter_and_scope` | `decision_unowned` asks who could arbitrate, not who signs off; coverage falls back to the owner's department |

## Running the app without Supabase

`schema.sql` is the whole contract in one file and loads clean into an empty database.
Supabase's Postgres is not reachable from every environment, so this is how the app gets
exercised end to end:

```
initdb -D /tmp/pg && pg_ctl -D /tmp/pg -o "-p 5432" start
createdb eitest && psql -d eitest -f db/schema.sql
DATABASE_URL="postgresql://postgres@127.0.0.1:5432/eitest" uvicorn app.main:app
python3 tests/check.py          # 47 checks over the write path, seconds, no API calls
```

Regenerate `schema.sql` with `./dump_schema.sh` after applying a migration. Quote
`DATABASE_URL` in `.env` if it contains a `&`, or `set -a; . ./.env` backgrounds half
the line and the app reports the variable unset.

## Why the write path is in the database

While the app was the only writer, `writers.py` was a fine place for the rules. It no
longer is: the sweep skill writes too, over the Supabase MCP, and a second write path
that reimplements the rules is a second set of bugs. Six weeks of that and half the
graph obeys the invariants and half doesn't.

So the rules moved down to where neither caller can route around them:

- a belief is attributed and never overwrites another holder's — divergence is the finding
- `held_by` may never be an AI actor — AI performs, humans hold
- consensus recomputes on a trigger, so no write path can skip it, and is never averaged
- an external actor is recorded but never placed in the client's structure
- names resolve to actors, nodes, assets and departments the same way everywhere
- a string that is not plausibly a name resolves to nobody, rather than becoming a person
- one person is one row, whichever form of their name arrives first

`app/writers.py` is now one function call per tool and nothing else.

## Why the queue ranks itself

`ei.v_gaps` used to carry a priority per rule — 10 for a missing root fit, 50 for a
single holder — which meant the order of the queue was an opinion typed once and applied
identically to a node nothing depends on and a node the whole business runs through.

The graph already knows how many things depend on a node, how much sits beneath it,
whether the expectations there are contested and whether anyone owns the decision.
`ei.v_node_leverage` exposes each of those as its own column and `ei.v_gaps` ranks on
their sum, so an order can be decomposed and argued with rather than taken on trust.

`ei.who_would_know` answers the other half. A gap nobody can be attributed to is not
actionable, and everything needed to name a person — the owner, the performer, holders on
adjacent nodes, the department lead — was already in the graph and simply not joined up.
It returns nothing when nothing in the graph would know, which is itself the finding.

## Org identity

An org is resolved by **email domain**, not by name. Names arrive spelled six ways;
domains don't, and the domain is also what the sweep searches on. `resolve_org` returns
candidates rather than guessing, because creating a duplicate org is the one mistake
that is painful to unwind — two half-graphs of the same client whose attributed beliefs
cannot simply overwrite each other.

`create_org` refuses to create an org without at least one domain.

Recordings are the exception, and `ei.org.recording_tag` is why. Plaud exposes no folder,
tag or label over its API — verified 23 August against the live account; the only handles
on a recording are its id, its name, its timestamps and the serial number of the device.
So a sweep scopes calls to a client by looking for an explicit token in the title, set by
hand and unique across orgs. Deriving it from the org name would be worse: names arrive
spelled six ways, and a substring match on a common word sweeps in calls that merely
mention the client.

## The skill queries this schema too

`ei.v_gaps`, `ei.v_coverage`, `ei.v_context_gaps`, `ei.v_depth_by_scope`, `ei.invite` and
every `ei.record_*` signature are read by the `/expectation-map` skill as well as by the
app. Its source is in `skill/`, and `tests/check_skill_sql.py` plans every query it
contains against a database loaded from `schema.sql`.

Run it after a migration. Dropping a column the app does not use is not evidence that
nothing uses it — that is exactly how `v_gaps.priority` and `invite.mode` came to be
selected by a skill that could no longer run.
