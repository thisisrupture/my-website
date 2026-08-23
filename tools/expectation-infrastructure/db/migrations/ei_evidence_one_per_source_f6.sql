-- F6 — 158 evidence rows for about 35 objects, and every one of them empty.
--
-- ei.attach_evidence writes a row whenever a session is passed, even when there is no
-- source at all: no type, no ref, no excerpt. So each re-assertion of the same node
-- laid down another indistinguishable row. Nodes averaged 6.2 evidence rows each and
-- none of them said anything the others did not.
--
-- Those session-only rows are not worthless — for edges and assets they are the only
-- record of which session produced them, and ei.audit_progress reads them. So the fix
-- is not to stop writing them, it is to write each one once.
--
-- The rule goes in a unique index rather than in the function, for the same reason
-- everything else here did: both the app and the sweep skill write, and a check that
-- lives in one caller is not a rule.

-- fold what is already there, keeping the earliest of each identical set
delete from ei.evidence e
 using ei.evidence keep
 where keep.target_type = e.target_type
   and keep.target_id   = e.target_id
   and coalesce(keep.session_id, '00000000-0000-0000-0000-000000000000'::uuid)
     = coalesce(e.session_id,    '00000000-0000-0000-0000-000000000000'::uuid)
   and coalesce(keep.source_type, '') = coalesce(e.source_type, '')
   and coalesce(keep.source_ref,  '') = coalesce(e.source_ref,  '')
   and coalesce(keep.excerpt,     '') = coalesce(e.excerpt,     '')
   and (keep.captured_at, keep.id) < (e.captured_at, e.id);

create unique index if not exists evidence_one_per_source on ei.evidence (
  target_type,
  target_id,
  coalesce(session_id, '00000000-0000-0000-0000-000000000000'::uuid),
  coalesce(source_type, ''),
  coalesce(source_ref, ''),
  md5(coalesce(excerpt, ''))
);

comment on index ei.evidence_one_per_source is
  'One evidence row per distinct account of a thing. Re-asserting the same fact from
   the same source in the same session is not a second piece of evidence.';


create or replace function ei.attach_evidence(p_org uuid, p_target_type text,
  p_target_id uuid, p_source_type text default null, p_source_ref text default null,
  p_source_label text default null, p_excerpt text default null,
  p_source_date date default null, p_captured_by text default null,
  p_session uuid default null)
returns uuid language plpgsql as $$
declare v uuid;
begin
  if p_source_type is null and p_excerpt is null and p_session is null then
    return null;
  end if;

  insert into ei.evidence (org_id, target_type, target_id, source_type, source_ref,
                           source_label, excerpt, source_date, captured_by, session_id)
  values (p_org, p_target_type, p_target_id, p_source_type, p_source_ref,
          p_source_label, p_excerpt, p_source_date, p_captured_by, p_session)
  on conflict do nothing
  returning id into v;

  if v is not null then return v; end if;

  -- already recorded. Return the row that got there first, so callers still have
  -- something to point at, and let the label improve if this account carried one.
  select id into v from ei.evidence
   where target_type = p_target_type and target_id = p_target_id
     and coalesce(session_id, '00000000-0000-0000-0000-000000000000'::uuid)
       = coalesce(p_session,  '00000000-0000-0000-0000-000000000000'::uuid)
     and coalesce(source_type, '') = coalesce(p_source_type, '')
     and coalesce(source_ref,  '') = coalesce(p_source_ref,  '')
     and coalesce(excerpt,     '') = coalesce(p_excerpt,     '');

  update ei.evidence set source_label = coalesce(source_label, p_source_label),
                         source_date  = coalesce(source_date,  p_source_date),
                         captured_by  = coalesce(captured_by,  p_captured_by)
   where id = v;
  return v;
end $$;
