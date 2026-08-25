-- ei_documents_and_passages
--
-- Documents the sweep draws on, and the passages it actually cites.
--
-- ── what this is for ─────────────────────────────────────────────────────────
--
-- `ei.evidence` already accepts `source_type => 'document'` with the Drive file id in
-- `source_ref`, so a row could always *carry* a quotation from a document. What it could
-- not do is find one. Every excerpt existed only where it was pasted, attached to the one
-- row it justified, with nothing recording which document it came out of, whether that
-- document was the client's or ours, or what else in it had ever been used.
--
-- So three things were impossible: asking "what does their own framework say about X"
-- without re-reading the file; knowing whether a claim rests on something the client
-- wrote or something Rupture wrote about the client; and noticing that a document has
-- been quoted forty times and is doing more work than anyone realised.
--
-- ── why passages and not full text ───────────────────────────────────────────
--
-- The obvious build stores every document's text. It is also the one that turns this
-- database into a copy of the client's Drive — confidential material, held by us,
-- indefinitely, most of it never used for anything.
--
-- What earns its place is the part the map actually rests on. If the sweep quoted it, it
-- is load-bearing and someone will one day ask where it came from. If it did not, the
-- file is a click away in Drive, where the client put it and where their own access
-- controls still apply.
--
-- The 2000-character ceiling on a passage is that principle made structural rather than
-- aspirational. A passage is the sentence and enough around it to be fair; a document
-- pasted into the excerpt field is not a citation, and the constraint says so.
--
-- ── the two folders ──────────────────────────────────────────────────────────
--
-- A document has to be one of two things and the difference matters more than anything
-- else about it:
--
--   Shared by client/   their artefacts. Evidence. What they said, in their own words,
--                       usually before we arrived.
--   Rupture working/    our thinking about them. Legitimate, valuable, and not evidence
--                       of anything except our own reasoning.
--
-- Collapse those two and the map starts quoting Rupture back to the client as though the
-- client had said it. That is the slow failure the whole method exists to prevent, and it
-- does not announce itself — it looks like a well-cited map.
--
-- The folder is the Drive equivalent of `org.recording_tag`: an unambiguous scoping
-- handle that a person sets on purpose, rather than an inference from content. Which is
-- why `source_class` is required and has no third value. A document found outside both
-- folders is an identity ambiguity, and the rule for those is unchanged: ask, never
-- resolve. `ei.record_document` refuses it rather than filing it somewhere plausible.

begin;

-- ── where the two folders live ────────────────────────────────────────────────

alter table ei.org add column if not exists client_folder_id  text;
alter table ei.org add column if not exists working_folder_id text;

comment on column ei.org.client_folder_id is
  'Drive folder id of this client''s "Shared by client" folder — their artefacts, which '
  'are evidence. The Drive equivalent of recording_tag: set by hand, so provenance is a '
  'fact about where a file sits rather than a guess from what it says.';

comment on column ei.org.working_folder_id is
  'Drive folder id of the "Rupture working" folder — our thinking about this client. '
  'Citable, but never as something the client said.';


-- ── the documents ─────────────────────────────────────────────────────────────

create table if not exists ei.document (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references ei.org(id) on delete cascade,
  source_ref    text not null,
  title         text not null,
  source_class  text not null check (source_class in ('client', 'rupture')),
  mime          text,
  location      text,
  authored_by   text,
  doc_date      date,
  added_by      text,
  added_at      timestamptz not null default now(),
  last_seen_at  timestamptz not null default now()
);

create unique index if not exists document_one_per_ref
  on ei.document (org_id, lower(source_ref));

create index if not exists document_org_class_idx
  on ei.document (org_id, source_class);

comment on table ei.document is
  'A document the sweep has drawn on. One row per file, keyed on the source system''s '
  'stable id, so a passage and an evidence row point at the same thing. The file itself '
  'stays where the client put it; this records that it exists, which folder it came from '
  'and therefore whether it is evidence or our own thinking.';

comment on column ei.document.source_ref is
  'The source system''s stable id — a Drive file id. Matches ei.evidence.source_ref on '
  'rows whose source_type is document, which is what joins a citation to its document.';

comment on column ei.document.source_class is
  'client = their artefact, evidence. rupture = our thinking about them, never evidence '
  'of what they believe. There is deliberately no third value: a document that belongs '
  'to neither folder is a question for Kristian, not a row.';

comment on column ei.document.authored_by is
  'Whoever the document says wrote it, as free text. Not an actor: a document author is '
  'often outside the client and putting them through ei.actor_id would place them in the '
  'org chart. Attribution of a belief is the expectation''s job, not the file''s.';


-- ── the passages ──────────────────────────────────────────────────────────────

create table if not exists ei.passage (
  id           uuid primary key default gen_random_uuid(),
  org_id       uuid not null references ei.org(id) on delete cascade,
  document_id  uuid not null references ei.document(id) on delete cascade,
  excerpt      text not null,
  locator      text,
  captured_by  text,
  captured_at  timestamptz not null default now(),
  tsv          tsvector generated always as (to_tsvector('english', excerpt)) stored,
  constraint passage_is_a_passage check (length(excerpt) between 1 and 2000)
);

create unique index if not exists passage_one_per_excerpt
  on ei.passage (document_id, md5(excerpt));

create index if not exists passage_tsv_idx on ei.passage using gin (tsv);

comment on table ei.passage is
  'The parts of a document the map actually rests on. Only what was cited: if nobody '
  'quoted it, the file is one click away in Drive and does not need a copy here.';

comment on constraint passage_is_a_passage on ei.passage is
  'A passage is a sentence and enough around it to be fair. Two thousand characters is '
  'well past that, and comfortably short of a document pasted in whole — which is the '
  'thing this table exists not to hold.';

comment on column ei.passage.locator is
  'Where in the document, in whatever form the document offers: a page, a heading, a '
  'row. It is what makes a citation checkable by somebody who was not there.';


-- ── writing them ──────────────────────────────────────────────────────────────

create or replace function ei.record_document(
  p_org          uuid,
  p_title        text,
  p_source_ref   text,
  p_source_class text,
  p_location     text default null,
  p_mime         text default null,
  p_doc_date     date default null,
  p_authored_by  text default null,
  p_captured_by  text default null
) returns text
language plpgsql as $$
declare v uuid; v_class text; v_existing text; v_new boolean := false;
begin
  if coalesce(btrim(p_source_ref), '') = '' then
    raise exception 'a document needs the source system''s file id; without it a '
                    'passage cannot be traced back and two copies cannot be told apart';
  end if;
  if coalesce(btrim(p_title), '') = '' then
    raise exception 'a document needs a title — it is what a person reads in the report';
  end if;

  v_class := lower(btrim(coalesce(p_source_class, '')));
  if v_class not in ('client', 'rupture') then
    raise exception 'source_class must be client or rupture, not %. A document outside '
                    'both folders is an identity ambiguity: ask which it is rather than '
                    'filing it under the likelier one.', coalesce(p_source_class, 'null');
  end if;

  select id, source_class into v, v_existing
    from ei.document
   where org_id = p_org and lower(source_ref) = lower(btrim(p_source_ref));

  if v is null then
    insert into ei.document (org_id, source_ref, title, source_class, mime,
                             location, authored_by, doc_date, added_by)
    values (p_org, btrim(p_source_ref), btrim(p_title), v_class, p_mime,
            p_location, p_authored_by, p_doc_date, p_captured_by)
    returning id into v;
    v_new := true;
  else
    -- fields fill in as they are learned; a later call never blanks an earlier one
    update ei.document
       set title        = coalesce(nullif(btrim(p_title), ''), title),
           mime         = coalesce(mime, p_mime),
           location     = coalesce(location, p_location),
           authored_by  = coalesce(authored_by, p_authored_by),
           doc_date     = coalesce(doc_date, p_doc_date),
           last_seen_at = now()
     where id = v;

    -- the one field a second call must not quietly change. Which folder a document
    -- sits in decides whether everything resting on it is evidence or our own reading,
    -- so a disagreement about it is a finding, not a correction.
    if v_existing is distinct from v_class then
      return format('document "%s" is already recorded as %s, not %s — nothing changed. '
                    'The same file cannot be the client''s artefact and our working note; '
                    'settle which folder it belongs in first.',
                    btrim(p_title), v_existing, v_class);
    end if;
  end if;

  return format('%s document "%s" (%s)', case when v_new then 'recorded' else 'updated' end,
                btrim(p_title), v_class);
end $$;

comment on function ei.record_document is
  'Find-or-create a document by its source id. Refuses a document with no folder class, '
  'because a guess there decides whether every claim resting on it counts as evidence.';


create or replace function ei.cite_passage(
  p_org         uuid,
  p_source_ref  text,
  p_excerpt     text,
  p_locator     text default null,
  p_captured_by text default null
) returns text
language plpgsql as $$
declare v_doc uuid; v_title text; v_class text; v uuid;
begin
  select id, title, source_class into v_doc, v_title, v_class
    from ei.document
   where org_id = p_org and lower(source_ref) = lower(btrim(coalesce(p_source_ref, '')));

  if v_doc is null then
    raise exception 'no document % for this client — record it first, so the passage '
                    'carries a folder class and cannot be read as evidence by accident',
                    coalesce(p_source_ref, 'null');
  end if;
  if coalesce(btrim(p_excerpt), '') = '' then
    raise exception 'an empty passage cites nothing';
  end if;
  if length(btrim(p_excerpt)) > 2000 then
    raise exception 'that is % characters — a passage, not a document. Cite the part '
                    'the claim rests on; the file itself stays in Drive.',
                    length(btrim(p_excerpt));
  end if;

  insert into ei.passage (org_id, document_id, excerpt, locator, captured_by)
  values (p_org, v_doc, btrim(p_excerpt), p_locator, p_captured_by)
  on conflict do nothing
  returning id into v;

  if v is null then
    return format('already held that passage from "%s" (%s)', v_title, v_class);
  end if;
  return format('stored a passage from "%s" (%s)%s', v_title, v_class,
                case when v_class = 'rupture'
                     then ' — our own writing, so anything resting on it is a synthesis'
                     else '' end);
end $$;

comment on function ei.cite_passage is
  'Store one cited passage against an already-recorded document. Deduplicates on the '
  'exact text, so re-citing the same sentence in a later sweep is not a second passage.';


-- ── reading them ──────────────────────────────────────────────────────────────

create or replace function ei.find_passage(p_org uuid, p_query text)
returns table (
  document_id  uuid,
  title        text,
  source_class text,
  locator      text,
  excerpt      text,
  source_ref   text,
  rank         real
)
language sql stable as $$
  select d.id, d.title, d.source_class, p.locator, p.excerpt, d.source_ref,
         ts_rank(p.tsv, websearch_to_tsquery('english', p_query)) as rank
    from ei.passage p
    join ei.document d on d.id = p.document_id
   where p.org_id = p_org
     and p.tsv @@ websearch_to_tsquery('english', p_query)
   order by rank desc, d.title
$$;

comment on function ei.find_passage is
  'Search what has already been cited. This is the point of storing passages: the skill '
  'can find a sentence it has seen before instead of only quoting one it happens to be '
  'reading. Always check source_class before treating a hit as something the client said.';


create or replace view ei.v_documents as
select
  d.id                                   as document_id,
  d.org_id,
  d.title,
  d.source_class,
  d.location,
  d.authored_by,
  d.doc_date,
  d.source_ref,
  d.added_at,
  d.last_seen_at,
  (select count(*) from ei.passage p where p.document_id = d.id)::int  as passages,
  (select count(*) from ei.evidence e
    where e.org_id = d.org_id and e.source_type = 'document'
      and lower(e.source_ref) = lower(d.source_ref))::int              as rows_resting_on_it
from ei.document d;

comment on view ei.v_documents is
  'Every document the sweep has drawn on, with how much of the graph rests on it. A '
  'document carrying twenty rows is doing more work than anyone decided it should, and '
  'is worth a second read; one carrying none was read and found empty, which is also '
  'worth knowing before somebody reads it again.';


create or replace view ei.v_citations as
select
  e.org_id,
  e.target_type,
  e.target_id,
  e.excerpt,
  e.source_label,
  e.source_date,
  d.id                          as document_id,
  d.title                       as document_title,
  d.source_class,
  (d.source_class = 'rupture')  as is_our_own_writing
from ei.evidence e
join ei.document d
  on d.org_id = e.org_id and lower(d.source_ref) = lower(e.source_ref)
where e.source_type = 'document';

comment on view ei.v_citations is
  'Which rows rest on which documents, and whether the document was the client''s or '
  'ours. is_our_own_writing is the laundering check: a client-attributed claim whose '
  'only support is a Rupture working document has quietly become evidence of itself.';

commit;
