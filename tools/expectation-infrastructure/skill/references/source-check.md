# The pre-flight source check

Run this before every sweep. It takes a couple of minutes and it is the difference
between a map Kristian can defend and a dense pile of email signatures.

The reason it exists: each source degrades differently. Gmail is findable by domain
whether or not anyone has organised it, but the *internal* Rupture conversation about
the client — often the richest material — is invisible without a label. Plaud is the
opposite: the content is excellent but a recording called `Recording 2026-08-14` cannot
be attributed to anyone. Drive sits in between. If you sweep without knowing which of
these is true, you don't know what your coverage means.

## What to check, per source

### Gmail

```
mcp__Gmail__search_threads
  query: "from:@acme.com OR to:@acme.com newer_than:1y"
  pageSize: 50
```

Then check for a client label: `mcp__Gmail__list_labels` and look for one matching the
company name.

Report:

- how many threads carry the domain in the last year
- the date of the oldest and newest
- **whether a client label exists** — if not, note that internal Rupture threads about
  this client (no client address on them) will not be found

A label is worth asking for once. If he'd rather not, you can partly compensate by
searching `subject:` and body terms for the company name, but say that you're doing it
and that it's a weaker net.

### Plaud

**Plaud has no folders, tags or labels.** Verified against the live account, 23 Aug 2026:
a recording carries only `id`, `name`, `created_at` / `start_at`, `serial_number` (the
device that made it) and `duration` — in the listing *and* in the full `get_file` record.
Anything Kristian organises inside the Plaud app is invisible here. Don't suggest folders;
they won't help.

So the title is the only handle, and the client's token for it lives in the database:

```sql
select name, recording_tag from ei.org where id = '…';
```

```
mcp__Plaud__list_files  query: "<the org's recording_tag>"
mcp__Plaud__list_files  date_from: "<recent>"   # to see naming quality overall
```

Use the tag, **not the company name**. A tag is a token Kristian put in the title on
purpose; a company name is a word that turns up in calls about other things. If
`recording_tag` is null, say so — the fix is one field on the client record in the app —
and treat Plaud as unscoped for this run rather than guessing with the name.

The `query` filter is a substring match on the recording **name**, so this source is
only as good as the naming. Two numbers matter:

- how many recordings match the recording tag
- of recent recordings generally, how many have a meaningful name versus a default one
  (`Recording`, a bare date, `New Recording 3`)

If a lot are unnamed, say so plainly: those recordings are invisible to this sweep, and
renaming them in Plaud is the single highest-value thing he could do before running.
Offer the alternative — he can paste or name specific file ids and you'll pull those
transcripts regardless of their names.

Two things to check and report while you're here, because both are cheap now and
expensive later:

- **Is the account dominated by a different engagement?** If most recordings belong to
  another client, note it. It means Plaud must be scoped by file id or by date against
  the calendar, never by topic keyword — the vocabularies overlap and a keyword sweep
  files one client's conversation under another's name.
- **Is the most recent relevant conversation actually in there?** A kickoff that happened
  yesterday and hasn't synced is usually the largest missing piece, and it's the cheapest
  to recover while it's fresh. Say so before sweeping rather than after.

Don't pull full transcripts during the check. Counting is enough; transcripts are phase 3.

**When you do pull them, in phase 3:** read the `transaction` block — the default. It
carries real speaker names, resolved from Speaker 1 / Speaker 2, and attribution is the
invariant the whole graph rests on. Never extract from `outline` or from
`mcp__Plaud__get_note`: an AI summary smooths exactly the divergence between two people
that is the most valuable thing this produces. Transcripts paginate — 50 utterances a
page, `next_cursor` to continue, 500 maximum — so loop until it is exhausted. A
thirty-minute call ran to 84 utterances; a ninety-minute one runs to several hundred, and
stopping at the first page silently truncates the richest source you have.

### Google Drive

```
mcp__Google_Drive__search_files
  query: "fullText contains 'Acme Health'"
mcp__Google_Drive__search_files
  query: "title contains 'Acme'"
```

Report:

- how many files mention the company, and how many have it in the title
- whether they cluster in one folder or are scattered
- whether the useful kinds are present — a brief, a deck, a process document, a tracker.
  A dozen invoices is not coverage.

A single client folder is worth more here than perfect naming.

## The readiness table

Produce exactly this, then a verdict:

```
| Source | Can see | Can't see | Worth fixing |
|---|---|---|---|
| Gmail  | 84 threads, Mar–Aug, domain match | internal threads (no client label) | add a label — 2 min |
| Plaud  | 3 tagged `[UMOTIF]` | 11 recent recordings untagged | tag them, or give me the ids |
| Drive  | 6 files, 2 in one folder | no process docs or brief found | point me at the folder |
```

**Verdict — one of three:**

- **Ready** — at least two sources carry real material and you can attribute it.
- **Thin** — enough to start, but the map will lean on one source. Name which, and what
  that biases it toward. (All-email maps over-represent whatever gets escalated; all-Plaud
  maps over-represent whoever talks most in meetings.)
- **Not worth running yet** — say so and stop. Suggest what would change it. A sweep that
  finds four threads and no recordings produces a map that looks like a finding and isn't.

Show the table and the verdict. Wait for him before sweeping. If he says go on a "thin"
verdict, that's fine — carry the caveat into the final report so the map records its own
coverage rather than implying completeness.
