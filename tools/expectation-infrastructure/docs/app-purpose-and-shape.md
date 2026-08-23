# What this app is for

*Settled 23 August 2026, in conversation. This supersedes the app's implied purpose in
`03-production-plan.md` Phase 7, which assumed the application would be the capture
instrument.*

## The one-line version

The `expectation-map` skill builds and updates the database. **This app is the window
onto what the skill built, and the means of closing what it could not reach.**

That single sentence resolves most of the design questions that were open, and it
reverses the assumption the current build was made on. The app was written as an
interview instrument with a viewer bolted on. It should be a viewer with an interview
instrument bolted on, and the interview should only ever run at a named gap.

## What it does

Four things, in the order I use them.

It **shows me what we know** about a client — the expectations we have captured, who
holds them, where they are contested and where they are thin.

It **tells me what we do not know that matters**, ranked by structural leverage rather
than by a priority number somebody guessed. The graph already knows how many things
depend on a node, whether an expectation there is contested and whether nobody owns the
decision, and that is a better measure of what to chase next than my intuition on the
day.

It **names who would know**, because a gap I cannot attribute to a person is not
actionable. Everything needed for this is already in the graph — the node's owner, who
performs the work, who holds expectations on adjacent nodes, who leads the department —
and it simply is not joined up yet.

It **closes the gap two ways**. Either I generate a link and the agent runs a
conversation scoped to those specific gaps, or I generate a list of questions and take
them into a call I run myself, and the transcript plugs the gaps when the skill next
runs. Both routes land in the same rows.

## What it is not

It is not where the thinking happens. Diagnosis, derivation and the client deliverable
happen in the skill, in a document, or in my head. If the app starts computing findings
it will be pretending to do analysis it is not doing, and I will trust it in exactly the
places I should not.

It is not the client's asset yet. Nobody from a client organisation logs in today.
Employees see one interview link and nothing else, ever. That will probably change, so
the schema stays scoped by organisation and Rupture's own working beliefs stay separable
from the client's rows, but no accounts get built until the read-only client view is a
real requirement rather than an anticipated one.

It is not a process map, and the map view must not drift into being one. `01-the-model.md`
is explicit that every process map is a lie about order that everyone agrees to tell, and
that bolting order back on is how this ends up as a worse version of process mining.

## The sections

**Map** — what we know, in three lenses over one canvas.

The default lens is **Expectations**, because the expectation set is the asset and this
is the lens that shows thinness at a glance: every node against the four kinds, with the
holders shown and the contested cells flagged. **Structure** is the composition tree,
department to workflow to node, which is what fit inherits down and threshold allocates
across. **Dependencies** is the edge graph with cross-branch edges highlighted, because
an edge between two branches that share no parent below the exec is the coordination cost
nobody owns, and the model says that is the real diagnostic.

Any workflow can be pulled out of the map on its own, read in dependency order, as an
artefact a client can point at and argue with. That is a reading of the graph rather than
a competing structure, and scoped to one workflow the claim about order is local and
defensible.

**Gaps** — what we do not know that matters, ranked by leverage, each one naming who
would know and why it matters.

**Ask** — where a gap becomes either a token link scoped to those gaps, or a question
list for a conversation I run myself. This is the section that turns the queue into
movement, and it is the one that does not exist today in any form.

**Sources** — every row's evidence, who said it, and which skill run or session wrote it.
A hand-correction is visible here as exactly that, which is what keeps the difference
between evidence and my own judgement honest.

## Who writes to the database

The skill writes most of it. Interviews write the rest. I can correct anything by hand,
and a hand-correction is stamped so it is never mistaken for evidence — the schema
already carries this as an evidence row with `source_type = 'note'` and `captured_by`
set to me, so it needs no new column, only a surface that shows it.

Everything still goes through the `ei.record_*` functions. The invariants stay in
Postgres precisely because there are now three writers rather than one.

## Where it lives

One Render web service alongside `rupture-tools`, in the `my-website` monorepo at
`tools/expectation-infrastructure`, behind Basic auth. Interviewees reach `/i/{token}`
with no login at all. This is settled and `DEPLOY.md` covers it.

---

## What this means for what is built

### Removed

The seventeen-question audit script and skeleton mode go entirely. The skill establishes
structure from real evidence, so a general structural audit run by the app is the wrong
instrument at the wrong time. That takes `AUDIT_SCRIPT`, `AUDIT_SYSTEM`, `audit.html`,
the two-mode split on sessions and invites, `ei.skeleton_spec`, `node.in_skeleton`, the
two skeleton readiness views and the skeleton toggle endpoint with it.

`app/interview.py` is currently 721 lines and roughly two-thirds of it exists to run that
audit. What survives is the depth protocol — rejection-led questioning, the repair rules,
the calibration probe — retargeted so that every session opens on a named gap.

### Changed

`ei.v_gaps` stops carrying a hardcoded priority per rule and computes rank from
structural leverage: downstream dependent count, whether the expectation is contested,
and whether the decision is unowned. It also gains a "who would know this" column,
resolved from the graph.

`ei.invite` gains a real link to the gaps an invite exists to close, replacing the
free-text `scope_note`. Without that, "context specific" is a promise the schema cannot
keep.

The console's seven tabs collapse to the four sections above. Transcript ingest stops
being an alternative hidden inside the Interviews tab, because the skill now owns that
road.

`static/map.html` becomes the three-lens canvas with Expectations as the default, and
gains the workflow pull-out.

### Kept, unchanged

The schema core, the `ei.record_*` write path and its five invariants, the eight fixes
from the 23 August run, the gap queue as the thing that decides what to ask next, the
archetype library, org scoping, and the coverage metric as a measure of capture progress
rather than as a finding.

### Not yet built, and honest about it

`ei.derived_draft` is read by the map and written by nothing. Autonomy grades and
human-call conditions are Phase 5 and do not exist. The composed-versus-authored delta
that `01-the-model.md` calls the most valuable computation in the system does not exist
either — `expectation.origin` allows `authored` and `composed`, and every row ever
written says `captured`. Threshold is stored as free text rather than allocated
relatively across a sibling set, so the compute-allocation map cannot be produced.

None of that blocks the app doing its job as described above. All of it blocks the
deliverable being as good as the model says it can be, and Phase 4 — checking whether
captured expectations actually predict accepted work — remains the gate that matters most
and has not been run.

## Open, and worth deciding before the build

Whether the composed-versus-authored delta gets built now or waits. It is the difference
between a map that records what people said and one that shows the gap between what a
business claims and what it does, and I am not yet sure whether that belongs in the app
or in the skill.

Whether Rupture's own working beliefs live in the same tables as the client's, marked, or
somewhere else entirely. Marking them is cheaper today and the answer only matters when a
client first logs in, but it is a schema decision and the migration gets more expensive
the longer it waits.
