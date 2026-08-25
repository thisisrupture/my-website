# The write contract

Every write goes through an `ei.record_*` function via `mcp__Supabase__execute_sql` on
project `upflzhglbfkslwysopll`. The functions are the only place the invariants are
enforced, and the app calls the same ones. Raw INSERT/UPDATE forks the graph — six weeks
of that and half the rows obey the rules and half don't.

Each function returns one line of text describing what it did. Read it: it will tell you
when something was rejected, when a belief diverges from someone else's, or when an
actor came out external.

## Provenance

Every content-bearing function takes a final `p_src` jsonb argument:

```json
{"type":"email","ref":"<message id>","label":"Re: Q3 planning",
 "excerpt":"the exact sentence","date":"2026-07-14","by":"sweep 2026-08-22"}
```

`type` is one of `email`, `recording`, `document`, `interview`, `artefact`,
`observation`, `desk-research`, `note`. Fill `ref` with the source system's stable id so
the row is one click from its justification. Always pass it on a swept write.

## Signatures

Parameters are shown in order. Use named arguments (`p_org => …`) — the functions have
many optional parameters and positional calls get fragile fast.

### Identity

```sql
ei.resolve_org(p_domain text, p_name text)
  -- returns candidates: org_id, org_name, sector, domains, match, note
  -- match is 'domain' (certain), 'name_exact', or 'name_partial'

ei.create_org(p_name text, p_domains text[], p_sector text) returns uuid
  -- refuses without at least one domain; that's the resolution key

ei.add_org_domain(p_org_id uuid, p_domain text, p_primary boolean)
  -- raises if the domain already belongs to another org
```

### Structure

```sql
ei.record_department(p_org, p_session, p_name, p_remit, p_objectives, p_led_by, p_parent)
  -- p_name null means "the department this session is scoped to"
  -- fields fill in as they're said; a later call never blanks an earlier one

ei.record_team_member(p_org, p_session, p_name, p_job_title, p_department,
                      p_reports_to, p_seniority, p_email)
  -- p_reports_to is a person's NAME, resolved and created if unseen
  -- p_seniority: junior | mid | senior | lead | exec
  -- PASS p_email whenever you have it. It's how the database decides internal vs
  --   external. An external person is recorded but never placed in the client's
  --   structure — no department, no manager, no seniority. Without the email it
  --   can't tell, and Rupture ends up in the client's org chart.
```

### The work

```sql
ei.record_node(p_org, p_session, p_name, p_purpose, p_performed_by, p_owner,
               p_parent, p_notes, p_src)
  -- find-or-create by name; existing fields are never blanked
  -- p_owner is who ANSWERS for it (can reject the work), not who does it
  -- p_parent must already exist as a node

ei.record_edge(p_org, p_session, p_from, p_to, p_edge_type, p_asset,
               p_confidence, p_notes, p_src)
  -- p_edge_type: informational | authorising | constraining | temporal
  -- p_confidence: high | medium | low
  -- record an edge only where the ABSENCE of the source would get the target's
  --   work rejected. "They talk to each other" is not an edge.

ei.record_asset(p_org, p_session, p_name, p_format, p_asset_type,
                p_typical_location, p_src)
  -- p_format: structured | semi | unstructured
  -- format caps autonomy at every node consuming it, so get it right

ei.record_framework(p_org, p_session, p_node, p_name, p_description)

ei.record_ai_use(p_org, p_session, p_node, p_sanctioned, p_visible_downstream, p_since)
  -- p_visible_downstream false is shadow use: the receiver is applying expectations
  --   to work produced under conditions they don't know about. Worth flagging.

ei.record_workflow_fact(p_org, p_session, p_workflow, p_key, p_value, p_src)
  -- p_key: boundaries | break_point | gates | outcome
```

### Expectations

```sql
ei.record_expectation(p_org, p_session, p_node, p_kind, p_statement, p_held_by,
                      p_confidence, p_volunteered, p_band, p_testable,
                      p_archetype, p_contested_with, p_notes, p_src)
  -- p_kind: output | process | fit | threshold
  -- p_held_by is a person's name. An AI actor cannot hold one — AI performs,
  --   humans hold — and the function refuses.
  -- consensus is computed by the database, never passed. Never average holders:
  --   a lone high-confidence holder is the excellence layer, not weak data.
  -- p_testable: can the holder say what would fail? If not, that node is judgement
  --   and pointing AI at it is how you lose trust. It's the most useful single
  --   field for the readiness read, so set it when the source supports it.
```

### Beliefs (audit answers)

```sql
ei.record_setup_item(p_org, p_session, p_key, p_value, p_confidence, p_held_by,
                     p_source, p_is_synthesis, p_src)
  -- p_key must exist in ei.context_spec — check first:
  --     select key, label, why, stage_name from ei.context_spec order by ord;
  -- p_source: client | desk-research | inferred | assumed
  -- p_held_by is who holds this belief. A second person's answer NEVER overwrites
  --   the first; both are kept, keyed by holder.
  -- Kristian's own read: p_source => 'inferred', p_is_synthesis => true, held by him.
```

## A worked write

```sql
select ei.record_node(
  p_org        => '…uuid…',
  p_session    => null,
  p_name       => 'Qualify the lead',
  p_purpose    => 'decide whether it is worth pursuing',
  p_performed_by => 'Sam Reid',
  p_owner      => 'Dana Vance',
  p_src        => '{"type":"email","ref":"18f2c…","label":"Re: pipeline",
                    "excerpt":"Sam qualifies then Dana signs it off",
                    "date":"2026-07-14","by":"sweep 2026-08-22"}'::jsonb
);
```

`p_session` is null for swept writes — there was no interview session. That's correct and
expected; sessions belong to the app's interviews.

Batch related writes into one `execute_sql` call with several `select` statements when
they don't depend on each other. Order matters where they do: a node before its parent
edge, an asset before the edge that carries it.
