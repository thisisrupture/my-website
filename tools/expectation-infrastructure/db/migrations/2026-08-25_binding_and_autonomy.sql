-- ei_binding_and_autonomy
--
-- What binds a node, how fresh it is, how much autonomy it supports, and who to
-- interrupt. The read path a system other than this app can consume.
--
-- ── the gap this closes ──────────────────────────────────────────────────────
--
-- Until now every caller could only read the expectations authored *at* a node. But
-- two of the four kinds do not live where they were written:
--
--   fit       inherits absolutely from every ancestor. A constraint stated once at the
--             top binds everything below it, and nothing recorded that.
--   threshold only means something against its siblings. "High" is not a property of a
--             node; it is a claim about where effort goes relative to the work beside it.
--
-- So the real set of standards binding a node existed nowhere — it had to be reassembled
-- by hand, by a human, every time. That is tolerable for a report somebody reads once
-- and fatal for the thing this database is actually for: being read by a system that has
-- to decide whether it may act here.
--
-- ── what an agent needs, in the order it needs it ────────────────────────────
--
--   ei.binding(node)          what must be satisfied here — inherited fit included,
--                             each with its holder, whether it is testable, whether it
--                             is contested, and how old it is
--   ei.v_threshold_context    how much is enough here, relative to the sibling work
--   ei.v_node_autonomy        act / assist / human-only / unmapped, computed, with the
--                             specific reason for every downgrade
--   ei.interrupt_target()     who to ask, for the kind of decision being asked about
--
-- Autonomy is computed, never asserted. A stored grade drifts from the graph the moment
-- somebody records a new expectation, and a stale autonomy grade is worse than none: it
-- is an instruction to proceed, issued on the strength of a standard that has since been
-- contested. ei.derived_draft therefore holds overrides only, and says who made them.
--
-- ── the criterion ────────────────────────────────────────────────────────────
--
-- `testable` says a standard *can* be failed against. It does not say what the test is,
-- so an agent can route on it but cannot check its own work with it. `criterion` is that
-- test, and it is deliberately allowed on output expectations only:
--
--   fit       is judgement by nature — that is what makes it the interruption boundary
--   threshold is relative, so there is nothing to check in isolation
--   process   is auditable, but not from the artefact in front of you
--   output    is the one kind where a check is both possible and worth writing
--
-- Anything broader turns the map into a documentation chore, and a documentation chore
-- rots. The constraint enforces the narrowness rather than trusting anyone to remember.

begin;

-- ── the test, where a test is possible ────────────────────────────────────────

alter table ei.expectation add column if not exists criterion text;

alter table ei.expectation drop constraint if exists expectation_criterion_scope;
alter table ei.expectation add constraint expectation_criterion_scope
  check (criterion is null or (kind = 'output' and testable));

comment on column ei.expectation.criterion is
  'What must be true for this standard to be met, written so a machine can check it. '
  'Output expectations only, and only where testable is already true: fit is judgement '
  'by nature, threshold is relative, and process cannot be checked from the artefact.';

-- Appending a parameter creates an overload rather than replacing the function, and two
-- definitions of one write path is exactly the drift ei.record_* exists to prevent. Drop
-- the fourteen-argument version explicitly; every caller uses named arguments, so the
-- extra optional parameter is invisible to them.
drop function if exists ei.record_expectation(uuid, uuid, text, text, text, text, text,
  boolean, text, boolean, text, text, text, jsonb);

create or replace function ei.record_expectation(
  p_org uuid, p_session uuid, p_node text, p_kind text, p_statement text, p_held_by text,
  p_confidence text, p_volunteered boolean default null, p_band text default null,
  p_testable boolean default null, p_archetype text default null,
  p_contested_with text default null, p_notes text default null,
  p_src jsonb default null, p_criterion text default null
) returns text
language plpgsql as $$
declare v_node uuid; v_holder uuid; v_against uuid; v_exp uuid;
        v_flag text := ''; v_new text := '';
begin
  v_node   := ei.node_id(p_org, p_node);
  v_holder := ei.actor_ref(p_org, p_held_by, p_session);

  -- An unattributed standard is the one thing this schema will not store. Divergence
  -- between holders is the product; a belief with no holder cannot diverge from
  -- anything.
  if v_holder is null then
    return format('ERROR: "%s" does not name a person who holds this. Ask whose '
                  'standard it is — a standard nobody holds cannot be enforced or '
                  'disagreed with.', coalesce(p_held_by, '(nothing)'));
  end if;

  if (select actor_kind from ei.actor where id = v_holder) = 'ai' then
    return 'ERROR: an AI cannot hold an expectation. AI performs, humans hold.';
  end if;

  -- A criterion is the machine-checkable form of a standard, and only one kind of
  -- standard has one. Refusing here rather than dropping it silently means the caller
  -- finds out that what they wrote was judgement, not a test.
  if p_criterion is not null and not (p_kind = 'output' and p_testable is true) then
    return format('ERROR: a criterion belongs on a testable output expectation, and '
                  'this is %s/testable=%s. Fit is judgement, threshold is relative, and '
                  'process cannot be checked from the artefact — put it in p_notes.',
                  p_kind, coalesce(p_testable::text, 'null'));
  end if;

  v_against := ei.actor_ref(p_org, p_contested_with, p_session);

  insert into ei.expectation (org_id, target_type, node_id, kind, statement, band, held_by,
                              archetype_id, origin, testable, confidence, consensus,
                              contested, contested_with, session_id, volunteered, notes,
                              criterion)
  values (p_org, 'node', v_node, p_kind, p_statement, p_band, v_holder,
          ei.archetype_id(p_archetype), 'captured', p_testable, p_confidence, 'single',
          v_against is not null, v_against, p_session, p_volunteered, p_notes,
          p_criterion)
  returning id into v_exp;

  perform ei.attach_src(p_org, 'expectation', v_exp, p_src, p_session);

  if v_against is not null then v_flag := ' [CONTESTED]'; end if;
  if p_archetype is null then
    v_new := ' [no archetype — counts toward the session quota]';
  end if;
  return format('recorded %s expectation on %s%s%s', p_kind, p_node, v_flag, v_new);
end $$;


-- ── how old is this standard ──────────────────────────────────────────────────

create or replace view ei.v_expectation_currency as
select
  e.id        as expectation_id,
  e.org_id,
  e.node_id,
  greatest(
    e.created_at::date,
    coalesce(s.conducted_at, e.created_at::date),
    coalesce((select max(coalesce(ev.source_date, ev.captured_at::date))
                from ei.evidence ev
               where ev.target_type = 'expectation' and ev.target_id = e.id),
             e.created_at::date)
  )                                                  as last_confirmed,
  (current_date - greatest(
    e.created_at::date,
    coalesce(s.conducted_at, e.created_at::date),
    coalesce((select max(coalesce(ev.source_date, ev.captured_at::date))
                from ei.evidence ev
               where ev.target_type = 'expectation' and ev.target_id = e.id),
             e.created_at::date)))                   as age_days,
  case
    when current_date - greatest(
           e.created_at::date,
           coalesce(s.conducted_at, e.created_at::date),
           coalesce((select max(coalesce(ev.source_date, ev.captured_at::date))
                       from ei.evidence ev
                      where ev.target_type = 'expectation' and ev.target_id = e.id),
                    e.created_at::date)) <= 90  then 'fresh'
    when current_date - greatest(
           e.created_at::date,
           coalesce(s.conducted_at, e.created_at::date),
           coalesce((select max(coalesce(ev.source_date, ev.captured_at::date))
                       from ei.evidence ev
                      where ev.target_type = 'expectation' and ev.target_id = e.id),
                    e.created_at::date)) <= 365 then 'ageing'
    else 'stale'
  end                                                as freshness
from ei.expectation e
left join ei.session s on s.id = e.session_id
where e.valid_to is null;

comment on view ei.v_expectation_currency is
  'When a standard was last confirmed by anything — the sweep that wrote it, the session '
  'it came from, or the most recent evidence attached to it — and how old that makes it. '
  'valid_to says a standard has been retired; this says nobody has looked at it in a '
  'year, which is the more common way a map becomes confidently wrong.';


-- ── what binds this node ──────────────────────────────────────────────────────

create or replace function ei.binding(p_node uuid)
returns table (
  node_id          uuid,
  expectation_id   uuid,
  kind             text,
  statement        text,
  criterion        text,
  band             text,
  testable         boolean,
  confidence       text,
  contested        boolean,
  held_by          text,
  held_by_id       uuid,
  contested_with   text,
  origin_node_id   uuid,
  origin_node_name text,
  inherited        boolean,
  distance         integer,
  last_confirmed   date,
  freshness        text
)
language sql stable as $$
  with recursive up (ancestor, distance) as (
      select p.parent_id, 1 from ei.node_parent p where p.child_id = p_node
    union
      select p.parent_id, u.distance + 1
        from up u join ei.node_parent p on p.child_id = u.ancestor
       where u.distance < 20          -- a malformed tree terminates rather than hangs
  ),
  src as (
    -- authored here: all four kinds
    select e.id as eid, 0 as dist, e.node_id as origin
      from ei.expectation e
     where e.node_id = p_node and e.valid_to is null
    union all
    -- inherited: fit only, from every ancestor, at any distance. Fit is the one kind
    -- that binds absolutely downward — output and process belong to the work they were
    -- written about, and threshold means nothing outside its own sibling set.
    select e.id, min(u.distance)::int, e.node_id
      from up u
      join ei.expectation e on e.node_id = u.ancestor
     where e.valid_to is null and e.kind = 'fit'
     group by e.id, e.node_id
  )
  select
    p_node, e.id, e.kind, e.statement, e.criterion, e.band, e.testable, e.confidence,
    e.contested, h.name, e.held_by, c.name,
    o.id, o.name, src.dist > 0, src.dist,
    cur.last_confirmed, cur.freshness
  from src
  join ei.expectation e on e.id = src.eid
  join ei.node o        on o.id = src.origin
  left join ei.actor h  on h.id = e.held_by
  left join ei.actor c  on c.id = e.contested_with
  left join ei.v_expectation_currency cur on cur.expectation_id = e.id
  order by (src.dist > 0),
           array_position(array['fit','output','process','threshold'], e.kind),
           e.created_at
$$;

comment on function ei.binding is
  'Everything that must be satisfied at this node, inherited fit included, with holder, '
  'testability, contest and age. This is the call a system makes before acting: reading '
  'ei.expectation directly returns only what was authored here, which is not the same '
  'thing and is never the whole answer.';


-- ── how much is enough, relative to the work beside it ────────────────────────

create or replace view ei.v_threshold_context as
select
  n.id                                    as node_id,
  n.org_id,
  n.name                                  as node_name,
  par.id                                  as parent_id,
  par.name                                as parent_name,
  t.band,
  a.name                                  as held_by,
  (select count(*) from ei.node_parent sp where sp.parent_id = par.id)::int  as siblings,
  (select count(*) from ei.node_parent sp
     join ei.expectation se on se.node_id = sp.child_id
    where sp.parent_id = par.id and se.kind = 'threshold'
      and se.valid_to is null and se.band = t.band)::int                     as siblings_same_band
from ei.node n
join ei.node_parent np on np.child_id = n.id
join ei.node par       on par.id = np.parent_id
join ei.expectation t  on t.node_id = n.id and t.kind = 'threshold' and t.valid_to is null
left join ei.actor a   on a.id = t.held_by;

comment on view ei.v_threshold_context is
  'A threshold read against the sibling set it allocates within. "High" on every node '
  'under one parent is not a ranking, it is a wish — siblings_same_band is what makes '
  'that visible rather than flattering.';


-- ── act, assist, or ask ───────────────────────────────────────────────────────

-- Dropped rather than replaced: the column list changes, and CREATE OR REPLACE cannot
-- add a column in the middle of one. v_autonomy reads it, so it goes first and comes
-- back below.
drop view if exists ei.v_autonomy cascade;
drop view if exists ei.v_node_autonomy cascade;

create view ei.v_node_autonomy as
with b as (
  select n.id as node_id, n.org_id, n.name, n.owner_actor_id, bd.kind, bd.testable,
         bd.criterion, bd.contested, bd.freshness, bd.inherited
    from ei.node n
    left join lateral ei.binding(n.id) bd on true
),
agg as (
  select
    node_id, org_id, name, owner_actor_id,
    count(kind)                                                          as binding_expectations,
    count(*) filter (where kind = 'output')                              as outputs,
    count(*) filter (where kind = 'output' and testable is not true)     as outputs_not_testable,
    count(*) filter (where kind = 'output' and criterion is not null)    as outputs_with_criterion,
    count(*) filter (where kind = 'output' and criterion is null)        as outputs_without_criterion,
    count(*) filter (where kind = 'fit' and testable is not true)        as fit_judgement,
    count(*) filter (where kind = 'fit')                                 as fits,
    count(*) filter (where contested)                                    as contested_binding,
    count(*) filter (where freshness = 'stale')                          as stale_binding
  from b group by node_id, org_id, name, owner_actor_id
),
inputs as (
  select x.to_node as node_id,
         count(*) filter (where a.format = 'unstructured')::int as unstructured_inputs,
         count(*) filter (where x.edge_type = 'authorising')::int as gates_in
    from ei.edge x left join ei.asset a on a.id = x.asset_id
   group by x.to_node
)
select
  g.node_id,
  g.org_id,
  g.name                                        as node_name,
  own.name                                      as owner,
  g.binding_expectations,
  g.outputs,
  g.outputs_not_testable,
  g.outputs_with_criterion,
  g.outputs_without_criterion,
  g.fit_judgement,
  g.contested_binding,
  g.stale_binding,
  coalesce(i.unstructured_inputs, 0)            as unstructured_inputs,
  coalesce(i.gates_in, 0)                       as gates_in,
  case
    when g.binding_expectations = 0 or g.outputs = 0        then 'unmapped'
    when g.outputs_not_testable > 0 or g.fit_judgement > 0  then 'human_only'
    when g.contested_binding > 0
      or coalesce(i.unstructured_inputs, 0) > 0
      or g.owner_actor_id is null
      or g.stale_binding > 0
      or g.outputs_without_criterion > 0
      or coalesce(i.gates_in, 0) > 0                        then 'assist'
    else 'autonomous'
  end                                           as grade,
  array_remove(array[
    case when g.binding_expectations = 0 then 'nothing is recorded as binding here' end,
    case when g.outputs = 0 and g.binding_expectations > 0
         then 'no output expectation — nothing states what the thing must be' end,
    case when g.outputs_not_testable > 0
         then g.outputs_not_testable || ' output standard(s) nobody can fail against' end,
    case when g.fit_judgement > 0
         then g.fit_judgement || ' inherited constraint(s) that are judgement, not tests' end,
    case when g.contested_binding > 0
         then g.contested_binding || ' contested standard(s) — no settled answer to work to' end,
    case when coalesce(i.unstructured_inputs, 0) > 0
         then i.unstructured_inputs || ' unstructured input(s) capping what can be relied on' end,
    case when g.owner_actor_id is null
         then 'no owner, so nobody can accept or reject the result' end,
    case when g.stale_binding > 0
         then g.stale_binding || ' standard(s) not confirmed in over a year' end,
    case when coalesce(i.gates_in, 0) > 0
         then 'a sign-off gates this work' end,
    case when g.outputs_without_criterion > 0
         then g.outputs_without_criterion || ' output standard(s) with no written test — '
              'a machine cannot check its own work against a sentence' end
  ], null)                                      as reasons,
  case
    when g.binding_expectations = 0 or g.outputs = 0
      then 'Do not act. Nothing here states what the output must be.'
    when g.outputs_not_testable > 0 or g.fit_judgement > 0
      then 'A human decides acceptance here: what binds this work is judgement, not a test.'
    when g.contested_binding > 0
      then 'Two people hold different standards here and nobody has settled it. Ask the '
           'arbiter before acting, not after.'
    when g.owner_actor_id is null
      then 'Nobody answers for this work, so nobody can accept the result. Find the owner first.'
    when coalesce(i.gates_in, 0) > 0
      then 'A sign-off gates this work. Produce, then stop at the gate.'
    when coalesce(i.unstructured_inputs, 0) > 0
      then 'The inputs are unstructured, so the output is only as good as the reading. '
           'A human should check it before it is relied on.'
    when g.stale_binding > 0
      then 'The standards here have not been confirmed in over a year. Re-check before '
           'treating them as current.'
    when g.outputs_without_criterion > 0
      then 'The standard here is testable but the test is not written down, so a person '
           'has to be the one checking. Writing the criterion is what changes that.'
    else 'The standards here are testable, the inputs are structured, and someone can '
         'accept the result.'
  end                                           as human_call
from agg g
left join ei.actor own on own.id = g.owner_actor_id
left join inputs i     on i.node_id = g.node_id;

comment on view ei.v_node_autonomy is
  'How much autonomy each node supports, computed from what binds it rather than from '
  'anyone''s opinion. The ladder: unmapped (nothing states what the output must be), '
  'human_only (what binds it is judgement), assist (testable, but contested, gated, '
  'unowned, stale or fed by unstructured input), autonomous. reasons names every '
  'downgrade, so the grade is arguable rather than oracular — and every reason is a '
  'piece of work that would raise it.';


-- ── an override is a decision, and decisions are attributed ───────────────────

create or replace function ei.record_autonomy_override(
  p_node uuid, p_grade text, p_human_call text, p_by text, p_why text default null
) returns text
language plpgsql as $$
declare v_computed text; v_name text;
begin
  select grade, node_name into v_computed, v_name
    from ei.v_node_autonomy where node_id = p_node;
  if v_computed is null then
    raise exception 'no such node';
  end if;
  if p_grade not in ('unmapped', 'human_only', 'assist', 'autonomous') then
    raise exception 'grade must be one of unmapped, human_only, assist, autonomous';
  end if;
  if coalesce(btrim(p_by), '') = '' then
    raise exception 'an override is a judgement, and a judgement needs a name against it';
  end if;

  insert into ei.derived_draft (node_id, autonomy, human_call, computed, notes)
  values (p_node,
          jsonb_build_object('grade', p_grade, 'computed_grade', v_computed,
                             'by', btrim(p_by), 'at', current_date, 'why', p_why),
          p_human_call, false, p_why)
  on conflict (node_id) do update
     set autonomy = excluded.autonomy, human_call = excluded.human_call,
         computed = false, notes = excluded.notes;

  return format('%s: overridden to %s (computed %s) by %s', v_name, p_grade, v_computed,
                btrim(p_by));
end $$;

comment on function ei.record_autonomy_override is
  'Override a computed autonomy grade. The computed value is stored alongside, with who '
  'overrode it and why — an override that hides what the graph said is indistinguishable '
  'from the graph being wrong.';

create or replace view ei.v_autonomy as
select
  a.*,
  (d.node_id is not null)                                       as overridden,
  coalesce(d.autonomy->>'grade', a.grade)                       as effective_grade,
  coalesce(d.human_call, a.human_call)                          as effective_human_call,
  d.autonomy->>'by'                                             as overridden_by,
  d.autonomy->>'why'                                            as override_reason
from ei.v_node_autonomy a
left join ei.derived_draft d on d.node_id = a.node_id and d.computed = false;

comment on view ei.v_autonomy is
  'The autonomy call a system should act on: computed, unless a named person has '
  'overridden it. Read this one; read v_node_autonomy when you want the graph''s own '
  'answer regardless of what anybody decided about it.';

-- The cascade above takes the client-facing view with it where the tenancy migration has
-- already run. Put it back, so the two can be applied in either order and neither leaves
-- the other half-built.
do $$
begin
  if exists (select 1 from pg_namespace where nspname = 'ei_client') then
    execute $v$
      create or replace view ei_client.autonomy as
      select
        a.node_id, a.node_name, a.owner,
        a.effective_grade      as grade,
        a.effective_human_call as human_call,
        a.reasons, a.overridden,
        a.binding_expectations, a.outputs, a.outputs_with_criterion,
        a.outputs_without_criterion,
        a.contested_binding, a.stale_binding, a.unstructured_inputs, a.gates_in
      from ei.v_autonomy a
      where a.org_id = ei.current_org()
    $v$;
    execute 'grant select on ei_client.autonomy to ei_client_reader';
  end if;
end $$;


-- ── who to interrupt ──────────────────────────────────────────────────────────

create or replace function ei.interrupt_target(p_node uuid, p_reason text)
returns table (actor_id uuid, actor_name text, basis text)
language plpgsql stable as $$
begin
  if p_reason not in ('acceptance', 'contested', 'gate') then
    raise exception 'reason must be acceptance (who can reject the work), contested '
                    '(who can settle the disagreement) or gate (who signs it off)';
  end if;

  if p_reason = 'acceptance' then
    return query
      select a.id, a.name, 'owns this node — can reject the work'::text
        from ei.node n join ei.actor a on a.id = n.owner_actor_id
       where n.id = p_node;
    return;
  end if;

  if p_reason = 'gate' then
    return query
      select distinct a.id, a.name,
             ('signs off "' || src.name || '", which authorises this work')::text
        from ei.edge x
        join ei.node src on src.id = x.from_node
        join ei.actor a  on a.id = coalesce(src.owner_actor_id, x.from_node)
       where x.to_node = p_node and x.edge_type = 'authorising'
         and src.owner_actor_id is not null;
    return;
  end if;

  -- Asked who would arbitrate where nothing is being argued about, say so plainly rather
  -- than returning the owner with a basis that reads as though a fight were under way.
  if not exists (select 1 from ei.expectation e
                  where e.node_id = p_node and e.valid_to is null and e.contested) then
    return query
      select a.id, a.name,
             'no disagreement recorded here; the owner would settle one'::text
        from ei.node n join ei.actor a on a.id = n.owner_actor_id
       where n.id = p_node;
    return;
  end if;

  -- contested. The owner arbitrates unless the owner is one of the people disagreeing;
  -- nobody arbitrates their own argument. Then it climbs, and if the tree runs out,
  -- ei.who_would_know does the routing it already does for the gap queue.
  return query
    with parties as (
      select e.held_by as who from ei.expectation e
       where e.node_id = p_node and e.valid_to is null and e.contested
      union
      select e.contested_with from ei.expectation e
       where e.node_id = p_node and e.valid_to is null and e.contested
    ),
    ladder as (
      select n.owner_actor_id as who, 0 as depth from ei.node n where n.id = p_node
      union all
      select par.owner_actor_id, 1
        from ei.node_parent np join ei.node par on par.id = np.parent_id
       where np.child_id = p_node
    )
    select a.id, a.name,
           case when l.depth = 0 then 'owns this node and is not party to the disagreement'
                else 'owns the work above it; the owner here is one of the people disagreeing'
           end::text
      from ladder l join ei.actor a on a.id = l.who
     where l.who is not null and l.who not in (select who from parties where who is not null)
     order by l.depth
     limit 1;

  if not found then
    -- The tree ran out. ei.who_would_know does the routing it already does for the gap
    -- queue — but it is allowed to return the owner, and here the owner may be one of
    -- the two people arguing. Naming a disputant as the arbiter is worse than naming
    -- nobody: it looks like an answer.
    return query
      with parties as (
        select e.held_by as who from ei.expectation e
         where e.node_id = p_node and e.valid_to is null and e.contested
        union
        select e.contested_with from ei.expectation e
         where e.node_id = p_node and e.valid_to is null and e.contested
      )
      select w.actor_id, w.actor_name,
             ('nobody owns the decision here — ' || w.basis)::text
        from ei.who_would_know(p_node) w
       where w.actor_id is not null
         and w.actor_id not in (select who from parties where who is not null);
  end if;

  if not found then
    return query
      select null::uuid, null::text,
             ('nobody in this graph is above the argument. That is the finding, not a '
              'routing failure: the standard here will be re-argued until somebody is '
              'given the decision.')::text;
  end if;
end $$;

comment on function ei.interrupt_target is
  'Who to stop and ask, for the kind of decision being asked about. acceptance is the '
  'owner; gate is whoever signs off the authorising work; contested climbs past anyone '
  'who is party to the argument, because an arbiter who is one of the two disputants is '
  'how a disagreement gets re-argued for months instead of decided.';

commit;
