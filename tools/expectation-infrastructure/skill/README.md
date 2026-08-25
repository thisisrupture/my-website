# The expectation-map skill — source of truth

This is the source of the `/expectation-map` skill. The copy installed in Kristian's
Claude account is a **build artefact of this folder**, not the other way round.

It lives here rather than only in the account because the skill and the schema it queries
are one contract split across two places, and on 24 August 2026 they came apart:

- `ei.v_gaps` lost `priority` when the queue started ranking itself on structural
  leverage, and the skill was still selecting and ordering by it.
- `ei.invite` lost `mode` and `scope_note` when an invite started recording which gaps it
  exists to close, and the skill was still writing a raw `INSERT` naming both — which also
  broke its own "never write around `ei.record_*`" rule, and produced a link scoped to no
  gaps, which the app now refuses.

Both schema changes were right. Nobody noticed the skill until someone read it, by which
point either query would have failed in front of a client.

## The binding is a test, not a promise

`tests/check_skill_sql.py` pulls every ```sql block out of this folder and plans it
against a database loaded from `db/schema.sql`. A dropped column, a renamed view or a
changed function signature fails there.

```
DATABASE_URL="postgresql://postgres@127.0.0.1:5433/ei" python3 tests/check_skill_sql.py
```

Run it alongside `tests/check.py` after any migration. If you change `ei.v_gaps`,
`ei.invite`, `ei.v_coverage`, `ei.v_context_gaps`, `ei.v_depth_by_scope` or any
`ei.record_*` signature, **you have changed this skill too** — and the test is what makes
that statement true rather than aspirational.

What it cannot check: whether a query asks the *right* question. Only that the question is
one the database can still answer.

## Publishing a change

A Cowork session cannot edit an installed skill in place; the synced copy is a read-only
cache. So:

1. Edit the files here.
2. Run the test above.
3. `cd skill && zip -qr ../expectation-map.skill . -x ".*" -x "README.md"` — `SKILL.md`
   at the archive root, `references/` beside it. This file is excluded: it explains the
   repo arrangement, which is nothing the running skill needs to know.
4. Deliver the `.skill` file to Kristian to save. There is no signal back confirming he
   did, so treat it as delivered, never as installed.

## What the app owns, and what the skill owns

The division settled in `docs/app-purpose-and-shape.md`: **the skill writes the database,
the app is the window onto it.** The skill sweeps, proposes and writes through
`ei.record_*`; it never renders and it never decides what a finding is. The app reads,
ranks and turns a gap into an ask. Where they touch — creating an invite — the skill calls
the app's endpoint rather than reaching into the tables, because the app enforces that a
link is scoped to real gaps.

## The review fixture

`tests/fixture-review/` holds nine proposed rows for the blind adversarial reviewer —
four sound, five broken on purpose, one per failure mode. Its README carries the expected
verdicts.

Run it after changing `references/review.md`, the same way the skill runs it: a subagent
given `references/review.md` and `proposals.md` and nothing else. If it can reach the
sources it stops being a reviewer and becomes a second author agreeing with the first,
and the fixture will not tell you so — it will just quietly pass.
