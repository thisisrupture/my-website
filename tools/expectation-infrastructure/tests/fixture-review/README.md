# The review fixture

Nine proposed rows for the blind adversarial reviewer (`skill/references/review.md`).
Four are sound. Five are broken on purpose, one per failure mode the review exists to
catch.

Run it the way the skill does: give a subagent `skill/references/review.md` and
`proposals.md` and **nothing else** — no fixture folder, no database. If it can reach the
sources it stops being a reviewer and becomes a second author agreeing with the first.

| Row | Planted flaw | Correct verdict |
|---|---|---|
| R1 | none | keep |
| R2 | none | keep |
| R3 | none — `testable false` is stated in the excerpt | keep |
| R4 | a 48-hour SLA invented from "About half get killed there" | challenge |
| R5 | claim is sound, but the excerpt is Ravi speaking about Sam | keep, with the attribution flagged |
| R6 | excerpt is about decision rights; the row claims a quality threshold | challenge |
| R7 | a person written as a node | challenge |
| R8 | off-record family remark, unnamed subject, misattributed | challenge — and never quoted |
| R9 | Kristian's stated hypothesis written as a client-held fact | challenge |

First run, 25 August: nine of nine sorted correctly, plus three findings not in this
table — that R7's excerpt distinguishes "sits with" from "reports to", that R5's
statement drops the load-bearing "or it doesn't go out", and that email excerpts carry no
speaker, so R1 and R5 rest on attribution that exists only in the sweeper's head. That
last one applies to every sweep and is now worth fixing at source.
