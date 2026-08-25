---
name: expectation-map
description: Build and extend Rupture's expectation map of a client company — the graph of how the business actually works, who holds which expectations, and where AI could fit. Sweeps Gmail, Google Drive and Plaud recordings for one company, proposes what to add to the graph, and produces the ranked list of what is still unknown and who to interview next. Use this whenever Kristian mentions mapping, auditing or "getting up to speed on" a client; whenever he asks what he still doesn't know about a company or who he should be talking to; after a kickoff, workshop or client call that should be captured; when he wants the interview list for a client refreshed; or any time he refers to the expectation map, the expectation graph, the workflow map, or the Expectation Infrastructure database. Also use it when he asks whether it's a good time to send out interviews for a client.
---

# Expectation map

The expectation map is the graph of how a client company actually works: nodes for
units of work, edges for what depends on what, and — the part that matters — the
expectations people hold about that work, attributed to the person who holds them.

Rupture's Focused Acceleration Model runs in five stages. This tool serves stages 4 and
5 only: where AI fits, and what its output would have to satisfy. Stages 1–3 use
traditional frameworks built elsewhere. Don't try to do strategy here.

Kristian is the user. He does the senior conversations himself; the app's interview
links are an instrument he deploys when the graph says an ask is worth spending. Your
job is everything around that: pull what has already been said into the graph, tell him
what is still missing, and tell him who to ask.

## The database is the contract

Everything lives in the `ei` schema of the Supabase project **Rupture Tools**
(`project_id: upflzhglbfkslwysopll`). Reach it with `mcp__Supabase__execute_sql`.

**Never write with raw INSERT or UPDATE.** The rules that make the map trustworthy —
attribution, no overwriting someone else's belief, humans hold and AI performs,
consensus recompute, external people staying out of the org chart — live in
`ei.record_*` functions. The app calls them too. Writing around them forks the graph.

Read `references/write-contract.md` before your first write in a session. It has the
exact signatures.

## Ask rather than assume

Assumptions get surfaced as questions. There are two kinds of not-knowing here and only
one of them is a question for Kristian — conflate them and the rule fails, because a run
that interrupts forty times with things that should have been gaps trains him to wave the
prompts through, and then the questions that mattered go through too.

**Identity ambiguities — ask, never guess.** Which client this recording belongs to.
Whether "Serena" and "Reena" are one person. Whether this company is already in the graph
under a different spelling. Whether a name is a person, a team or a job title. These get
asked because a wrong answer poisons the graph quietly: two half-graphs of one client
whose attributed beliefs cannot simply overwrite each other.

**Knowledge gaps — never ask, write them down.** Nobody owns this node. This expectation
isn't testable. Two people disagree and nobody settles it. That is not your uncertainty,
it is the client's, and it already has a home — `ei.v_gaps`, ranked, with a name against
it. Asking Kristian would be asking the wrong person a question the queue routes properly.

The database already refuses to guess in exactly the right places, and its errors are
already phrased as questions: `ei.actor_id` raises on an ambiguous first name
(*"Sam is ambiguous here — could be Sam Fletcher, Sam Okoye. Use the full name."*),
`ei.clean_name` resolves a string that isn't plausibly a name to **nobody** rather than
inventing a person, `ei.resolve_org` returns candidates rather than picking one, and
`ei.create_org` refuses without a domain.

**So the rule is not new behaviour — it is refusing to route around behaviour that already
exists.** Handed *"Sam is ambiguous"*, a model will happily adapt by inventing a surname.
Don't:

> On an ambiguity error from any `ei.record_*` function, do not retry with a guess.
> Collect it and ask.

Hold anything that depends on an unresolved ambiguity, and ask **once**, at the end of the
run, numbered — each question stating what you would assume if he doesn't answer, and what
you skipped as a result. One interruption per run, not one per source.

When he answers, that answer is **his judgement, not evidence**. It goes in the way a hand
correction does — `source_type => 'note'`, `captured_by` set to him — so the Sources view
shows it as a correction rather than as something a client said. Without that, in four
months a disambiguation reads back as testimony.

## The run

Five phases. Do them in order and don't skip phase 2 — it is the one that stops you
building a confident, wrong map.

### 1. Resolve the company

Resolve by **email domain**, not by name. Names arrive spelled six ways; domains don't,
and the domain is what the sweep searches on.

```sql
select * from ei.resolve_org('acme.com', 'Acme Health');
```

- **A `domain` match** — that's the company. Proceed, and say which one.
- **A `name_exact` or `name_partial` match with a new domain** — stop and ask. It could
  be a subsidiary, a rebrand, or a different company entirely.
- **Nothing** — propose creating it and wait for a yes. Creating a duplicate org is the
  one mistake that is painful to unwind: two half-graphs of the same client whose
  attributed beliefs can't simply overwrite each other. Everything downstream can flow
  without asking; this can't.

```sql
select ei.create_org('Acme Health', array['acme.com','acmehealth.co.uk'], 'Healthcare');
```

Read the scoping handles while you are here — they are what scope Plaud and Drive in
phase 2, and a null one is worth flagging at resolution rather than discovering
mid-sweep:

```sql
select id, name, sector, recording_tag, client_folder_id, working_folder_id
  from ei.org where id = '…';
```

`recording_tag` is the token to look for in a recording's title. The two folder ids are
the same idea for Drive: `client_folder_id` holds what the client shared — their
artefacts, which are evidence — and `working_folder_id` holds Rupture's own thinking
about them, which is citable but is never evidence of what the client believes. Which
folder a file sits in is something somebody decided on purpose; what a file looks like
from reading it is a guess.

Put the resolved identity in the first line of every report you produce —
`Acme Health (acme.com)` — so a wrong resolution is visible immediately rather than
three runs later. Never infer the company from ambient project context.

### 2. Check the sources before you sweep

A sweep across badly labelled sources produces volume that looks like coverage: a dense,
confident graph built from email signatures and calendar invites. The check exists to
make that impossible to do by accident.

Read `references/source-check.md` and run it. It produces a short readiness table —
what each source can see, what it can't, and what Kristian would need to fix — plus a
verdict: **ready**, **thin**, or **not worth running yet**.

Show him the table and the verdict before sweeping. If it's thin, say precisely what
would improve it (usually: name the Plaud recordings, add a Gmail label, put the files
in one folder) and let him decide whether to fix it now or proceed knowing what's
missing. Proceed if he says so — but never silently.

### 3. Sweep

Only ingest sources tied to the org's domains or ones Kristian explicitly attaches. A
passing mention of another client in a thread is not a source for that client.

Read `references/extraction.md` for what counts as a node, an edge, an expectation, a
belief — and, just as importantly, what to throw away.

Work source by source and keep a running list of candidate writes. Don't write yet.

### 4. Propose, don't write

End the sweep with a table of proposed writes. Each row carries what it is, the exact
function call it would become, a confidence, and **where it came from** — the message,
file or recording, and the sentence.

Group by kind (structure, work, expectations, beliefs) and put the highest-value rows
first. If there are more than about 25 proposals, show the top ones by value and say how
many you're holding back rather than dumping everything.

### 4b. Have it reviewed by something that has not read the sources

Before you show him the table, hand it to an adversarial reviewer — a subagent, given the
proposed rows and their excerpts and **nothing else**. No files, no folder, no database.

The reason it must be blind is the reason the step exists. By the time you have swept a
thread you know what was meant, so when you attach one sentence as justification you
judge it against everything in your head and it looks sufficient. Nobody reading that row
in four months will have any of that. They will have the claim and the excerpt. Give the
reviewer exactly what the record preserves and it will tell you whether the record stands
up.

Read `references/review.md` for what to ask it and what to do with the verdicts. In
short: it returns keep / weaken / challenge per row, it has no veto, and **challenged rows
sort to the top of the table** — in twenty-five proposals, the three it argued with are
the three worth his attention.

Then ask him to confirm — all, some, or none. Volume is not the goal. A proposal he
rejects costs nothing; a wrong row written into the graph costs a lot later, because
someone will read it back as evidence.

**One distinction you must never blur:** what a person *said* is a belief attributed to
them (`p_source => 'client'`). What Kristian or you *worked out* is a synthesis
(`p_source => 'inferred'`, `p_is_synthesis => true`). Both belong in the graph. If they
merge, in four months he'll be reading his own reasoning back as client evidence.

### 5. Recompute the gaps and name who to ask

After writing, read `references/gaps.md` and produce the queue.

The ranking is not "what's missing" — everything is missing. It's **what's missing that
would change a recommendation**, and every entry needs three things: the gap, who would
know, and whether it's worth the ask. Client goodwill is finite; he gets roughly two
rounds of asking people for time before it becomes an imposition. Part of the queue's
job is to stop him spending that on something he could infer.

Then read `ei.v_autonomy`. It grades every node — autonomous, assist, human_only,
unmapped — from what actually binds it, inherited constraints included, and names the
reason for every downgrade. That table is the stage-4 answer in the form Kristian sells
it: what could be pointed at AI today, what needs a person in the loop, what is judgement
and must stay that way, and what nobody has specified well enough to say. Report it with
its reasons, never as a bare grade.

Finish with the readiness call per area, in his terms: *the commercial workstream is
dense enough that interviewing the two people either side of the lead handoff would pay;
operations is still too thin for an interview to return anything but org chart.*

If he wants the interview list acted on, create invites — see `references/gaps.md`.

## Report format

Use this shape. It is short on purpose; the map is in the database, not the report.

```
# Acme Health (acme.com)

## Sources
[readiness table + verdict]

## Proposed
[grouped table: what · from · confidence · review — challenged rows first]

## Written
[one line per write, or "nothing written — awaiting your yes"]

## What we still don't know
[ranked by leverage: gap · who would know · worth asking?]

## Where work could be pointed at AI
[from ei.v_autonomy: node · grade · why not higher — reasons always shown]

## Readiness
[per area: interview now / not yet, and why]

## Questions for you
[numbered identity ambiguities — what I'd assume, and what I skipped.
 Omit the section entirely when there are none.]
```

## Things that go wrong

**Sweeping before resolving.** You end up with two half-graphs. Resolve first, always.

**Treating an org chart as a finding.** Names and titles are cheap and the sweep will
produce hundreds. A node earns its place only if someone could reject the work at it.

**Recording Rupture as part of the client.** Pass emails to `ei.record_team_member` and
the database marks anyone outside the client's domains external and keeps them out of
the structure. Without the email it can't tell.

**Reconciling divergence.** If two senior people say different things about the same
key, record both. Never average them, never flag the discrepancy to either of them, and
never let a later answer overwrite an earlier one. Where they disagree is the most
valuable thing this produces.

**Guessing which client a recording belongs to.** Plaud carries no domain and no folders,
so a recording with no tag in its title is an identity ambiguity, not a puzzle to solve
from the content. Leave it out, and ask.

**Quoting a Rupture document as though the client had said it.** A working note of
Kristian's and a process document the client wrote are both "a document" once they are
excerpts on a page. The folder is what tells them apart, which is why
`ei.record_document` refuses a document that belongs to neither and why nothing resting
on a `rupture` document may be attributed to a client actor.

**Re-ranking the gap queue by hand.** `v_gaps.leverage` counts the edges; you would be
eyeballing them. Take the order and spend your judgement on whether an ask is worth
spending, which is the part the database cannot see.

**Letting the reviewer see the sources.** It stops being a reviewer and becomes a second
author agreeing with the first. Blind is the whole mechanism.

**Writing without provenance.** Every `ei.record_*` takes a `p_src` jsonb argument.
Machine-gathered claims need it more than hand-typed ones, not less — Kristian must be
one click from the sentence that justifies any row.

## Running again

The skill holds no state; the graph is the state. Run it after a kickoff, again after
three more meetings, again in month four. Each run picks up from what is already known
rather than starting over, which is why the source check and the proposal step matter:
they're what keeps a re-run from silently duplicating a previous one's guesses.

## Reference files

- `references/write-contract.md` — the `ei.record_*` signatures and the invariants
- `references/source-check.md` — the pre-flight check, per source
- `references/extraction.md` — what counts, what to discard
- `references/review.md` — the blind adversarial pass over the proposals
- `references/gaps.md` — the gap queries, ranking, and creating invites
