# The adversarial review

Between proposing and writing, every row goes past a reviewer that has not read the
sources. This is phase 4b. It costs one subagent call and it is the cheapest quality
control in the whole method, because of the asymmetry it protects:

**A proposal Kristian rejects costs nothing. A wrong row written into the graph costs a
lot** — somebody reads it back as evidence in four months, and by then the thread it came
from is buried.

## Why the reviewer must not see the sources

This is the whole design, and it is easy to get wrong by being generous.

By the time you have swept a thread you *know what was meant*. You have read the reply,
the correction, the tone. So when you write a claim and attach one sentence as its
justification, you judge that sentence against everything you have in your head — and it
looks sufficient, because you are filling the gaps yourself.

Nobody who reads that row later will have any of that. They will have the claim and the
excerpt. That is the whole record.

So the reviewer gets exactly what the record will preserve — the proposed row and its
`p_src` excerpt — and nothing else. It cannot fill a gap from context, because it has no
context. If the evidence does not stand up alone in front of the reviewer, it will not
stand up alone in front of a client either.

## What the reviewer is asked

Give it the proposal rows, one per line, each with: what it would write, the function
call, the confidence, and the verbatim excerpt with its source label and date. No files,
no folder access, no database.

It returns a verdict per row.

**keep** — the excerpt says the thing the row claims.

**weaken** — the substance is right but the row overstates it. Usually: confidence should
drop from high to medium, or `testable` was guessed rather than evidenced, or the
statement is sharper than the sentence supporting it. Say which field and to what.

**challenge** — the row does not follow from its excerpt. Say what the excerpt actually
supports instead.

The eight tests, in the order they catch things:

1. **Does this excerpt, alone, say this?** Not "is this plausible given the excerpt" —
   *does the sentence say it*. Inference is the failure mode; plausibility is how it
   disguises itself.
2. **Could someone reject work at this node?** A person is not a node. A meeting is not a
   node. A project name is not a node unless someone answers for its output.
3. **Could the named holder hold this?** An expectation belongs to whoever can send the
   work back. A doer describing their own work is a belief about it, not the standard.
4. **Is `testable` evidenced or guessed?** A guess here is worse than a null, because it
   decides whether the node ever gets pointed at AI.
5. **Is `confidence` honest?** `high` means stated plainly by someone in a position to
   know, or visible in an artefact. An email in which someone describes their own work is
   medium at best.
6. **Is this a restatement of something already in the graph?** Same claim, new words, no
   new content.
7. **Is a belief dressed as a fact?** What a person said is theirs and attributed. What
   anyone worked out is a synthesis. If the row blurs them, challenge it.
8. **Would you show this excerpt to the person it is about?** Off-record remarks, health,
   anything about someone's employment they did not say themselves. If it makes you
   hesitate, the answer is no — and the fix is to paraphrase into `p_notes` and leave
   `excerpt` empty, not to quote around it.

## What happens to the verdicts

**The reviewer does not have a veto.** It annotates; Kristian decides. A reviewer that
can silently delete rows is just a second author with less information, and its mistakes
would be invisible in exactly the way this method exists to prevent.

So the proposal table gains a review column, and **challenged rows sort to the top** —
that is the point of the exercise. In a sweep of twenty-five proposals, the three the
reviewer argued with are the three worth his attention, and the rest can be approved as a
block.

Weakened rows are written as weakened unless he says otherwise: dropping a confidence is
not a decision worth interrupting him for. Challenged rows are not written until he rules.

Report the disagreement honestly. If you think the reviewer is wrong, say so and why —
that is a more useful line than quietly writing the row anyway.

## When to run more than one

One reviewer is the default and is enough for a normal sweep.

Run three, independently, when the sweep is large enough that the proposal table is being
approved as a block rather than read, or when a single row would be expensive to have
wrong — anything that would put a named person in a client's structure, or attribute a
standard to someone who did not state it. Take a row as challenged if any of the three
challenges it. They are cheap and they disagree in useful ways.

Do not run three identical reviewers and count votes as if that were evidence. If you
want genuinely independent looks, give each one a different lens — one on attribution,
one on whether the excerpt supports the claim, one on what would embarrass somebody.

## What this does not catch

The reviewer can only see what was proposed. It cannot tell you about the standard nobody
mentioned, the person nobody named, or the workflow that never came up. **Everything it
approves is still only as good as the sweep was wide.** That is what the gap queue and
the saturation signal are for, and neither is a substitute for the other.
