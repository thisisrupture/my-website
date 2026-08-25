# Northwind Clinical — a fixture client

Fictional. Every person, address and document here is invented. It exists so the
`expectation-map` skill can be run end to end against material whose right answer is
known in advance, rather than against a real client where nobody can grade the result.

- `email/` — threads, as they would arrive from Gmail
- `calls/` — Plaud transcripts, speaker-attributed
- `drive/` — documents, laid out the way a real client's Drive is:
  - `shared-by-client/` — their artefacts. Evidence.
  - `rupture-working/` — our thinking about them. Citable, never evidence of what they
    believe.
  - and one file in neither, which is there on purpose
- `notes/` — Kristian's own notes, which are his judgement and not client evidence

**Northwind Clinical** (`northwindclinical.com`) runs patient recruitment for clinical
trials. Five people. Recording tag `NORTHWIND`, client folder `shared-by-client`,
working folder `rupture-working`.

The answer key is deliberately not in this folder. It is `docs/fixture-answer-key.md`,
and anything running the skill against this fixture must not read it.
