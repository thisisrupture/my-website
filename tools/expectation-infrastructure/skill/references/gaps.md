# The gap queue

Everything is missing. The queue's job is not to list absences — it's to say **what is
missing that would change a recommendation**, who would know it, and whether it's worth
the ask.

Client goodwill is finite. Kristian gets roughly two rounds of asking people for time
before it becomes an imposition. So a gap he could close himself from an artefact, or
one that wouldn't change what he recommends either way, should not be on this list at
all.

## The three queries

### 1. Missing context — the things nobody has said

```sql
select key, label, why, stage_name, required, beliefs, distinct_beliefs
  from ei.v_context_gaps
 where org_id = '…' and not captured
 order by required desc, ord;
```

`distinct_beliefs > 1` on a *captured* key is not a gap — it's a finding. Surface those
separately as **divergence**, never as something to go and resolve.

```sql
select key, label, distinct_beliefs
  from ei.v_context_gaps
 where org_id = '…' and captured and distinct_beliefs > 1
 order by distinct_beliefs desc;
```

### 2. Thin nodes — work with no expectations attached

```sql
select name, owner, owner_department, performed_by, expectations,
       has_output, has_process, has_fit, has_threshold, holders, contested,
       edges_in, edges_out
  from ei.v_coverage
 where org_id = '…'
 order by expectations asc, (edges_in + edges_out) desc
 limit 20;
```

Sort matters: a node with no expectations but many edges is load-bearing and unspecified,
which is the most valuable place to spend an interview. A node with no expectations and
no edges is probably not a node at all — consider proposing its removal rather than an
interview about it.

Nodes with `holders = 1` are worth a second holder. Nodes with `owner is null` are worth
one question: *who answers for this?*

### 3. The rule-based gaps — already ranked, and already attributed

```sql
select node_name, key, rule, question, why,
       leverage, dependents, descendants, contested, decision_unowned,
       who_would_know, who_would_know_basis
  from ei.v_gaps
 where org_id = '…'
 order by leverage desc, key, rule;
```

`v_gaps` carries no `priority` column. It used to, and the number was an opinion typed
once against each rule and then applied identically to a node nothing depends on and a
node the whole business runs through. It now ranks on structure instead:

- `dependents` — nodes downstream of this one along dependency edges, transitively
- `descendants` — how much sits beneath it in the composition tree, which is what fit
  inherits down and threshold allocates across
- `contested` — expectations here that two people disagree about
- `decision_unowned` — contested, with no authorising edge into the node, so nobody is
  allowed to settle it

`leverage` is their sum, with a flat 3 each for contested and for an unowned decision.
The components are separate columns on purpose: **the order is meant to be argued with,
not taken on trust.** If a rank looks wrong, read the components and say which one is
lying — usually it means an edge is missing from the graph, which is itself a finding.

Group by node before showing him. A node's four unknowns are one conversation, not four
separate asks.

## Who would know

A gap without a name against it isn't actionable.

**For a rule-based gap, don't work it out — read it.** `v_gaps` already carries
`who_would_know` and `who_would_know_basis`, resolved by `ei.who_would_know(node)`, which
walks: the node's owner, then anyone already holding a standard there, then whoever
performs the work, then a holder either side of a dependency, then the owner of the work
it sits inside, then the department lead. Never an AI actor, never someone external.

When it returns **nothing**, that is not a missing feature. It means nobody in the graph
can be attributed this work, and *that* is the gap — the first question is "who answers
for this?", not the one the rule generated. Say so in those words.

The two queries below are for the cases the function does not cover: context gaps, which
hang off the org rather than a node, and the pair either side of a handoff.

**For a context gap** — senior people who haven't answered it yet:

```sql
select a.name, a.job_title, d.name as department, a.seniority
  from ei.actor a
  left join ei.department d on d.id = a.department_id
 where a.org_id = '…'
   and not a.is_external
   and a.actor_kind = 'person'
   and coalesce(a.seniority,'') in ('lead','exec','senior')
   and not exists (select 1 from ei.org_context c
                    where c.org_id = a.org_id and c.key = '<the key>'
                      and c.held_by = a.id)
 order by case a.seniority when 'exec' then 1 when 'lead' then 2 else 3 end, a.name;
```

**For a thin node** — the people either side of it:

```sql
select distinct a.name, a.job_title, a.seniority,
       case when a.id = n.owner_actor_id then 'answers for it'
            when a.id = n.performed_by   then 'does the work'
            else 'in the owning department' end as relation
  from ei.node n
  join ei.actor a
    on a.id in (n.owner_actor_id, n.performed_by)
    or (a.department_id = n.department_id and a.seniority in ('lead','senior'))
 where n.org_id = '…' and n.name = '<node name>' and not a.is_external;
```

The pair either side of a handoff is worth more than either alone: that's where the
expectation is unspoken, and asking only one side gets you their version of it.

## Ranking, and the honest part

**Don't re-rank what the database ranked.** `leverage` already encodes "a load-bearing
node with no expectations beats an isolated one" — that was the hand-written heuristic
this section used to carry, and the graph computes it better because it counts the edges
rather than eyeballing them. Take the order as given and spend your judgement on the part
the database genuinely cannot see.

Context gaps have no leverage score, since they hang off the org rather than a node.
Interleave those by `required desc` and say plainly that you are doing it.

The part only you can do is the **ask judgement** — whether a gap is worth spending
finite client goodwill on:

- **worth asking** — only a person can supply it and it changes something
- **infer it** — an artefact would answer this; don't spend an ask
- **already answered elsewhere** — someone said it, it's in the graph, just thin

## The readiness call

Don't schedule. Signal. Per area:

```sql
select scope, known_nodes, expectations, depth_pct, nodes_fully_specified,
       nodes_with_2plus_holders, nodes_with_no_owner, contested
  from ei.v_depth_by_scope
 where org_id = '…'
 order by known_nodes desc;
```

Say it in his terms: *the commercial workstream has eleven known nodes and three with
expectations — dense enough that interviewing the two people either side of the lead
handoff would pay. Operations has four nodes and no owners; an interview there returns
org chart, not expectations. Leave it until the sweep or a session gives it some shape.*

Then the reading he actually wants, which is not "how much have we captured" but **what
could now be pointed at AI, and what must not be**:

```sql
select node_name, grade, owner, reasons
  from ei.v_autonomy
 where org_id = '…'
 order by array_position(array['autonomous','assist','human_only','unmapped'], grade),
          node_name;
```

Four grades, computed from what binds each node rather than from anyone's opinion:
**autonomous** (testable standards, structured inputs, an owner who can accept the
result), **assist** (a person decides whether it passes), **human_only** (what binds it
is judgement — the interruption boundary), **unmapped** (nothing states what the output
must be, so nothing can be pointed at it).

`reasons` is the useful column. Every entry is both an explanation and a piece of work:
*"2 unstructured input(s)"* is a procurement fix, *"1 contested standard"* is a decision
somebody has to be given, *"testable, but no criterion written"* is fifteen minutes with
the owner. Say which are worth doing, and never give a grade without its reasons — a bare
grade reads as a verdict, and it is an argument.

Depth is measurable. Breadth never is — you cannot know what you haven't heard of, and
the only honest signal is saturation: new sources stop producing new nodes and edges. If
the last two runs added nothing new to an area, say so. That's the closest thing to
"we've covered it" the map can honestly offer, and saying it plainly is worth more to a
client than a complete-looking map that quietly isn't.

## Creating invites

Only when Kristian asks for the list to be acted on.

**Never `insert into ei.invite` directly.** Two reasons, and both are recent. The `mode`
and `scope_note` columns no longer exist — a raw insert written against them errors. And
an invite now has to say which gaps it exists to close: rows in `ei.invite_gap`, one per
`(node_key, rule)`, carrying the question text as it stood when the link was made. A link
scoped to nothing closes nothing, so the app refuses to create one.

Go through the app, which does both halves in one call:

```
POST https://<app host>/api/console/invite      (Basic auth: CONSOLE_USER / CONSOLE_PASSWORD)
{
  "org_id": "…uuid…",
  "person_name": "Sam Reid",
  "job_title": "Bid Manager",
  "department_id": null,
  "gaps": [
    {"key": "n-003", "rule": "contested_unowned"},
    {"key": "n-003", "rule": "no_owner"}
  ]
}
```

It returns `{token, path, gaps}`. Report the link back as
`https://<app host>/i/<token>` so he can send it.

`key` and `rule` come straight from the `v_gaps` rows you just showed him — that pair is
a gap's identity everywhere, because `v_gaps` is computed and a gap has no id of its own.

**Why the question text is frozen into the link.** The graph moves under the queue. If
the gap closes from another source on Tuesday, someone opening the link on Thursday should
still be asked what they were sent to answer, not whatever the queue says that morning.
`ei.v_invite_scope` reports how many gaps a link was sent to close and how many are still
open, which is the only honest answer to "did that interview work".

If the app is not reachable, say so and stop rather than falling back to raw SQL. A link
in the database that the app would have refused is worse than no link.

**The other route out of the queue.** If he is running the conversation himself rather
than sending a link, he does not need an invite at all — the app's
`POST /api/console/questions` returns the same gaps as a numbered question list and
writes nothing. The transcript is what closes them, on the next run of this skill.
