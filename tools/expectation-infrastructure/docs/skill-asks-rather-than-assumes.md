# The skill asks rather than assumes

Settled 23 August 2026, in conversation. A rule for the `expectation-map` skill, and for
anything else that writes to the `ei` schema.

**Assumptions are surfaced as questions.** But there are two kinds of not-knowing, and
only one of them is a question for Kristian. Conflate them and the rule collapses: the
skill interrupts forty times a sweep with things that should have been gaps, he stops
reading the prompts, and the questions that actually mattered get waved through too.

## Ambiguities — always ask, never guess

Which client is this call about. Whether "Serena" and "Reena" are one person. Whether
this organisation is already in the database under a different spelling. Whether a name
in a transcript is a person, a team or a job title.

These get asked because a wrong answer poisons the graph quietly and is expensive to
unwind. Two half-graphs of the same client cannot simply be merged: their attributed
beliefs would overwrite each other, and attribution is the thing the model rests on.

The database already refuses to guess in exactly these places, and its errors are already
phrased as questions:

- `ei.actor_id` raises on an ambiguous first name — *"Sam is ambiguous here — could be
  Sam Fletcher, Sam Okoye. Use the full name."*
- `ei.clean_name` resolves a string that is not plausibly a name to **nobody**, rather
  than inventing a person
- `ei.resolve_org` returns candidates rather than picking one
- `ei.create_org` refuses to create an organisation without an email domain

**So the rule is not new behaviour, it is refusing to route around behaviour that already
exists.** `app/interview.py` hands tool errors back to the model so it can adapt — and a
model handed *"Sam is ambiguous"* will adapt by inventing a surname. Hence the rule has
to be explicit rather than implied:

> On an ambiguity error from any `ei.record_*` function, do not retry with a guess.
> Collect it and ask.

Nothing that depends on an unresolved ambiguity gets written until it is answered.

## Gaps — never ask, write them down

Nobody owns this node. This expectation is not testable as written. Two people disagree
and nobody is authorised to settle it. No threshold has ever been stated here.

These are not the skill's uncertainty. They are the client's, and they already have a
home: `ei.v_gaps` computes them, ranks them by structural leverage, and names who would
know. Asking Kristian would be asking the wrong person a question the queue already
routes correctly.

## Shape of a batch

A sweep runs over many sources at once, so questions are collected rather than fired one
at a time:

1. Write everything that is unambiguous.
2. Hold anything that depends on an unresolved ambiguity.
3. At the end, ask once — numbered, each question stating what the skill would assume if
   no answer comes, and what it has skipped as a result.

One interruption per sweep, not one per call.

## An answer is a judgement, not evidence

When Kristian answers, that answer is his, not something a client said. It lands the same
way a hand correction does — an `ei.evidence` row with `source_type = 'note'` and
`captured_by` set — so the Sources section shows it as a correction rather than as
testimony. No new column; the path already exists.

Without this, six weeks later a disambiguation reads as something the client told us.

## First instance: Plaud

Plaud exposes no folders over its API — verified 23 August against the live account.
Neither the recording list nor the file record carries a folder, tag or label; the only
handles are id, name, `created_at` / `start_at`, `serial_number` and duration. Client
scoping therefore runs on a naming convention matched with `list_files(query=...)`.

Which means an untagged recording is exactly the ambiguity this rule is about. **The
skill must not infer the client from the content of the call.** It lists what it skipped,
and it asks.
