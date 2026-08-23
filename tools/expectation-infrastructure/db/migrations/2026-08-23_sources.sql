-- ei_sources
--
-- Every row in the graph got there from somewhere. ei.evidence has carried that since
-- the provenance migration, but nothing has ever read it back in a form a person can
-- scan, which means the difference between "two people said this in an interview" and
-- "Kristian typed it" has been invisible at exactly the moment it matters.
--
-- Hand corrections need no new column. An evidence row with source_type = 'note' and
-- captured_by set is already the record of a judgement rather than a piece of evidence;
-- what was missing was a surface that shows it as one.

begin;

create or replace view ei.v_sources as
select
  e.id,
  e.org_id,
  e.target_type,
  e.target_id,
  e.source_type,
  e.source_label,
  e.source_ref,
  e.source_date,
  e.excerpt,
  e.captured_at,
  e.captured_by,
  e.session_id,
  s.conducted_at                                   as session_date,
  sub.name                                         as session_subject,
  -- a judgement, not a finding. This is the one distinction the section exists to keep.
  (e.source_type = 'note' and e.captured_by is not null) as is_hand_correction,
  -- what the row is about, in the words a person would use for it
  case e.target_type
    when 'node' then (select n.name from ei.node n where n.id = e.target_id)
    when 'expectation' then (
      select coalesce(a.name || ' — ', '') || left(x.statement, 90)
        from ei.expectation x left join ei.actor a on a.id = x.held_by
       where x.id = e.target_id)
    when 'asset' then (select a.name from ei.asset a where a.id = e.target_id)
    when 'actor' then (select a.name from ei.actor a where a.id = e.target_id)
    when 'edge' then (
      select f.name || ' → ' || t.name
        from ei.edge x
        join ei.node f on f.id = x.from_node
        join ei.node t on t.id = x.to_node
       where x.id = e.target_id)
    when 'context' then (select c.key from ei.org_context c where c.id = e.target_id)
  end                                              as about,
  -- the node it hangs off, where there is one, so Sources can be read from the map
  case e.target_type
    when 'node' then e.target_id
    when 'expectation' then (select x.node_id from ei.expectation x where x.id = e.target_id)
    when 'edge' then (select x.to_node from ei.edge x where x.id = e.target_id)
  end                                              as node_id
from ei.evidence e
left join ei.session s on s.id = e.session_id
left join ei.actor sub on sub.id = s.subject_role;

comment on view ei.v_sources is
  'Every row''s evidence: who said it, in which session or document, and whether it is '
  'evidence at all or a hand correction. A correction shows as exactly that, which is '
  'what keeps the difference between what the client said and what we decided honest.';

commit;
