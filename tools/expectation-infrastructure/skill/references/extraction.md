# What to extract, and what to throw away

The sweep will surface far more than belongs in the graph. Most of what an email thread
contains is scheduling, pleasantries and restatement. The discipline here is subtractive:
the map is valuable because it is small and load-bearing, not because it is complete.

## The one test for a node

**Could someone reject the work at this point?**

If yes, it's a node — at any scale. "Make the company profitable" and "check the claims
in the copy" are both legitimate nodes; the schema is recursive on purpose. If no one can
send it back, it's an activity, not a node, and it belongs in a note at most.

This test is why an org chart is not a finding. The sweep will hand you hundreds of names
and titles. A person is not a node. A meeting is not a node. A project name is not a node
unless someone answers for its output.

## The four kinds of expectation

An expectation is what the work has to satisfy. Four kinds, and they behave differently:

- **output** — what the thing itself must be ("it names a number")
- **process** — how it must have been arrived at ("two people reviewed it")
- **fit** — what it must sit consistently with; inherits absolutely from above, binds
  selectively ("it can't contradict the positioning")
- **threshold** — how much is enough, relative to the other work at that level; these
  allocate against a bounded total, so they only make sense in company with siblings

The most valuable field on an expectation is `p_testable`: can the holder say what would
fail? An expectation nobody can fail against is judgement, and judgement is exactly what
you don't automate. Set it when the source supports it and leave it null when it doesn't
— a guess here is worse than a gap.

## Where expectations actually show up in swept material

Rarely as statements. Almost always as **rejections and friction**:

- "this isn't what I asked for" — an unmet expectation; the next two messages usually
  name it
- "can you add the competitive angle before it goes out" — an output expectation, and an
  authorising edge
- "we can't send this until legal have seen it" — an authorising edge and a gate
- "the deck came back covered in comments again" — a break point; ask which comments
- a document with tracked changes — the changes are the expectation, in the clearest
  form you will ever find it

Chase the friction. A thread where something went wrong is worth twenty where it didn't.

## Beliefs versus statements versus your own reading

Three different things, and merging them is the failure that ruins the map slowly:

1. **What a person said**, attributed to them — `p_source => 'client'`, `p_held_by` set.
2. **What Kristian worked out** — `p_source => 'inferred'`, `p_is_synthesis => true`,
   held by him. Legitimate and valuable; just never dressed as evidence.
3. **What you inferred while sweeping** — same as (2) but held by nobody unless he
   claims it. Prefer proposing it as a question for the gap queue over writing it.

If two senior people say different things about the same key, record both. Don't
reconcile, don't average, don't flag it to either of them. Divergence between senior
people is the single most valuable thing this produces, and pointing it out makes people
revise toward consensus, which destroys it.

## Edges

Record an edge only where **the absence of the source would get the target's work
rejected**. Four types:

- **informational** — the target needs the content
- **authorising** — the target can't proceed without a sign-off
- **constraining** — the source limits what the target may do
- **temporal** — pure sequence, nothing else

"They're in touch a lot" is not an edge. "Marketing can't brief without the segmentation"
is.

Edges across department boundaries are worth more than edges inside one. The inside ones
tend to be known; the handoffs are where the expectations are unspoken and where the
work actually breaks.

## What must never reach an excerpt

`ei.evidence.excerpt` stores text verbatim, attributed and timestamped, against the
client it concerns — and the end point of an expectation map is something a client
eventually reads. So the excerpt field is not a neutral scratchpad.

Recordings and threads contain more than the meeting. A Plaud transcript starts before
the call gets going and keeps running after it ends; email threads carry asides. Off-record
conversation, remarks about named individuals, personal or health information, anything
about someone's employment that they didn't say themselves — none of it belongs in an
excerpt even when it sits next to something you do want.

Do this mechanically rather than relying on judgement in flight: when a transcript opens
with social conversation, start extracting from where the substance starts and say in your
report which portion you skipped. If a useful claim is genuinely entangled with material
like that, paraphrase the claim in `p_notes` and leave `excerpt` empty rather than quoting
around it. An excerpt you'd hesitate to show the person it's about doesn't go in.

## Scoping the sweep, per source

The rule is "only sources tied to this org", but each source enforces that differently:

- **Gmail** — the domain does the work: `from:@domain OR to:@domain`, plus the client
  label. Reliable.
- **Drive** — the two folders on the client record, by parent id, plus title matches.
  Reliable, and the folder also settles whose document it is (below).
- **Plaud** — has no domain, and no folders exist in the API at all. Names are often
  auto-generated topic summaries that carry no client name, so matching on the company
  name is unreliable in both directions. Match on the org's `recording_tag`, on an
  explicit file id, or by date against the calendar — never on topic keywords.

That last one matters more than it looks. If Kristian's recordings are dominated by
another engagement, a topic-keyword sweep for a healthcare client will happily pull in a
different client's conversations — same vocabulary, different company, and now one
client's material is filed under another's name. Scope Plaud by identity, not by subject.

**When you can't establish which client a recording belongs to, do not infer it from the
call's content — ask.** Leave it out of the sweep, carry it into the questions you put at
the end of the run, and name the recording so he can answer in one word. This is the first
and most common instance of the rule in SKILL.md: an identity ambiguity is asked, never
guessed, because a recording filed under the wrong client cannot simply be moved
afterwards — its attributed beliefs would overwrite someone else's.

## Documents: whose is it, and what to keep

Two folders on the client record, and everything about a document follows from which one
it is in:

- **`client_folder_id`** — "Shared by client". Their artefacts. Evidence. A process
  document, an org chart, a framework they use, a brief. What they wrote, usually before
  we arrived, which is exactly what makes it worth more than what anyone says in a
  meeting about it.
- **`working_folder_id`** — "Rupture working". Our thinking about them. Legitimate and
  often the sharpest material in the engagement, and not evidence of anything except our
  own reasoning.

Record the document, then cite from it:

```sql
select ei.record_document(
  p_org => '…uuid…', p_title => 'Bid process v3', p_source_ref => '<the drive file id>',
  p_source_class => 'client', p_location => 'Shared by client/Process',
  p_doc_date => '2026-05-01', p_captured_by => 'sweep 2026-08-25');

select ei.cite_passage(
  p_org => '…uuid…', p_source_ref => '<the drive file id>',
  p_excerpt => 'Pricing cannot start until the feasibility pack has been signed off.',
  p_locator => '§ 4 Handoffs', p_captured_by => 'sweep 2026-08-25');
```

**Cite only what a claim rests on.** The function caps a passage at 2000 characters and
that ceiling is the whole design: the file itself stays in Drive, where the client put it
and where their access controls still apply. Storing everything would make this database
a second copy of their material, most of it never used for anything, held by us
indefinitely. Storing the load-bearing sentences makes the map defensible.

**A document in neither folder is an identity ambiguity.** Not a puzzle to solve from the
content — the same rule as an untagged recording, for the same reason. `record_document`
refuses it. Carry it into the questions at the end of the run, named, so he can answer in
one word.

**And never attribute a claim from a `rupture` document to a client actor.** Kristian's
own read of a client is a synthesis: `p_source => 'inferred'`, `p_is_synthesis => true`,
held by him. If it comes back as something the client believes, the map has started
laundering our thinking as evidence — the slow failure that ruins it, and the one that
looks like a well-cited map right up until somebody checks. `ei.v_citations` has
`is_our_own_writing` for exactly this; read it before reporting.

## What to discard outright

- scheduling, availability, calendar logistics
- signatures, disclaimers, out-of-offices, mailing-list traffic
- anyone on a non-client domain being treated as part of the structure (pass their email
  and the database handles it)
- restatements of something already in the graph with no new content
- anything from a source that isn't tied to this org's domains

## Confidence

Be honest and be sparing with `high`:

- **high** — stated plainly by someone in a position to know, or visible in an artefact
- **medium** — clear from context, or stated by someone one step removed
- **low** — your reading of indirect evidence

An email in which someone describes their own work is medium at best; what people say
they do and what the artefacts show are different things, and the artefacts win. If a
document contradicts what someone said, record both and note the contradiction — it is a
finding, not a problem to resolve.
