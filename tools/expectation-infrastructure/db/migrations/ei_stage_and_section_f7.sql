-- F7 — v_stage_readiness returns seven rows for five stages.
--
-- The cause is that ei.context_spec.stage_name is carrying two different things.
-- Stage 2 is called "Define the standard" for four items and "Your area" for two;
-- stage 3 is "Discover the market advantage" for four and "Your team" for three. One
-- of those is the Focused Acceleration Model stage; the other is the section of the
-- audit conversation the item belongs to. They are different axes and neither is wrong
-- — they were just in the same column, so grouping by it split the stages.
--
-- The console had already lost the second axis: it prints a heading only when the
-- stage NUMBER changes, so "Your area" and "Your team" never appeared. Separating the
-- two columns fixes the view and gives those headings back.

alter table ei.context_spec add column if not exists section text;

update ei.context_spec set section = stage_name where section is null;

-- one name per stage: the one the first item in that stage carried
update ei.context_spec s
   set stage_name = f.stage_name
  from (select distinct on (stage) stage, stage_name
          from ei.context_spec order by stage, ord) f
 where s.stage = f.stage and s.stage_name is distinct from f.stage_name;

comment on column ei.context_spec.stage is
  'Focused Acceleration Model stage, 1 to 5.';
comment on column ei.context_spec.section is
  'The part of the audit conversation this item belongs to. Several sections can sit
   inside one stage — "Your area" and "Your team" are both asked while stages 2 and 3
   are being covered.';


create or replace view ei.v_context_gaps as
-- section is appended last: create or replace view can add columns at the end but
-- cannot reorder the ones already there.
 SELECT o.id AS org_id, s.key, s.ord, s.label, s.why, s.stage, s.stage_name, s.required,
    (EXISTS ( SELECT 1 FROM ei.org_context c
       WHERE c.org_id = o.id AND c.key = s.key
         AND length(TRIM(BOTH FROM COALESCE(c.value, ''::text))) > 0)) AS captured,
    ( SELECT count(*) FROM ei.org_context c
       WHERE c.org_id = o.id AND c.key = s.key AND c.held_by IS NOT NULL) AS beliefs,
    ( SELECT count(DISTINCT c.value) FROM ei.org_context c
       WHERE c.org_id = o.id AND c.key = s.key AND c.held_by IS NOT NULL) AS distinct_beliefs,
    (EXISTS ( SELECT 1 FROM ei.org_context c
       WHERE c.org_id = o.id AND c.key = s.key AND c.is_synthesis)) AS synthesised,
    s.section
   FROM ei.org o CROSS JOIN ei.context_spec s;


-- now one row per stage, because stage_name is functionally dependent on stage
create or replace view ei.v_stage_readiness as
 SELECT org_id, stage, stage_name,
    count(*) FILTER (WHERE captured) AS captured,
    count(*) AS items,
    count(*) FILTER (WHERE required AND NOT captured) AS required_missing,
    sum(beliefs) AS beliefs,
    count(*) FILTER (WHERE distinct_beliefs > 1) AS divergent_items
   FROM ei.v_context_gaps g
  GROUP BY org_id, stage, stage_name;
