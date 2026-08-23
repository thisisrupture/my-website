-- ei_gaps_by_leverage
--
-- ei.v_gaps used to carry a hardcoded priority per rule: root_fit_missing was always 10,
-- single_holder was always 50, and the order of the queue was therefore an opinion
-- somebody typed once, applied identically to a node nothing depends on and a node the
-- whole business runs through.
--
-- The graph already knows better. It knows how many things depend on a node, how much
-- sits beneath it, whether the expectations there are contested and whether anybody owns
-- the decision. That is a measure of what to chase next; a number in a case statement is
-- not.
--
-- Two objects do the work:
--
--   ei.v_node_leverage  the structural facts, one row per node, each component exposed
--                       as its own column so a rank can be argued with rather than
--                       taken on trust.
--
--   ei.who_would_know   a gap nobody can be asked about is not actionable. Everything
--                       needed to name a person is already in the graph — it simply was
--                       not joined up.
--
-- ei.v_gaps then keeps the same rules (they are good rules; the reasons they fire are
-- unchanged) and loses `priority` entirely.

begin;

-- ── structural leverage ───────────────────────────────────────────────────────

create or replace view ei.v_node_leverage as
with recursive
-- everything downstream of a node along dependency edges. UNION rather than UNION ALL,
-- so a cycle in the edge graph terminates instead of running forever — dependency
-- graphs of real businesses are not acyclic and pretending otherwise hangs the console.
downstream (root, node) as (
    select x.from_node, x.to_node from ei.edge x
  union
    select d.root, x.to_node from downstream d join ei.edge x on x.from_node = d.node
),
-- everything beneath a node in the composition tree. Fit inherits down this and
-- threshold allocates across it, so a node with a large subtree and no fit captured is
-- a bigger hole than the same node standing alone.
subtree (root, node) as (
    select p.parent_id, p.child_id from ei.node_parent p
  union
    select s.root, p.child_id from subtree s join ei.node_parent p on p.parent_id = s.node
)
select
  n.id                                              as node_id,
  n.org_id,
  n.key,
  n.name,
  (select count(*) from downstream d where d.root = n.id)::int   as dependents,
  (select count(*) from subtree   s where s.root = n.id)::int    as descendants,
  c.contested::int                                  as contested,
  c.holders::int                                    as holders,
  (n.owner_actor_id is null)                        as no_owner,
  -- a contested expectation with no authorising edge into the node: the disagreement
  -- is real and nobody is allowed to settle it, so it defaults to whoever is busiest
  (c.contested > 0 and not exists (
     select 1 from ei.edge x
      where x.to_node = n.id and x.edge_type = 'authorising'))   as decision_unowned,
  -- reach, plus a flat bump for each of the two conditions that make a gap urgent
  -- rather than merely large. Three is deliberate and arguable: it puts a contested
  -- leaf above a quiet node with two dependents, and no higher.
  ( (select count(*) from downstream d where d.root = n.id)
  + (select count(*) from subtree   s where s.root = n.id)
  + case when c.contested > 0 then 3 else 0 end
  + case when c.contested > 0 and not exists (
      select 1 from ei.edge x
       where x.to_node = n.id and x.edge_type = 'authorising') then 3 else 0 end
  )::int                                            as leverage
from ei.node n
join ei.v_coverage c on c.node_id = n.id;

comment on view ei.v_node_leverage is
  'How much rides on each node: dependency reach, subtree size, contest and ownership. '
  'The components are separate columns on purpose — a rank you cannot decompose is a '
  'rank you cannot argue with.';


-- ── who would know ────────────────────────────────────────────────────────────

create or replace function ei.who_would_know(p_node uuid)
returns table (actor_id uuid, actor_name text, basis text)
language sql stable as $$
  with candidate as (
    -- 1. accountability first. The person who answers for the work holds the standard
    --    whether or not they have ever articulated it.
    select 1 as rank, a.id, a.name, 'answers for this work'::text as basis
      from ei.node n join ei.actor a on a.id = n.owner_actor_id
     where n.id = p_node

    union all
    -- 2. somebody has already said something about this node. They will say more.
    select 2, a.id, a.name, 'already holds a standard here'
      from ei.expectation e join ei.actor a on a.id = e.held_by
     where e.node_id = p_node and e.valid_to is null

    union all
    -- 3. the person who does it. Weaker than the receiver, but they know the work.
    select 3, a.id, a.name, 'does this work'
      from ei.node n join ei.actor a on a.id = n.performed_by
     where n.id = p_node

    union all
    -- 4. a holder on either side of a dependency. They accept or supply what moves
    --    across the edge, so they can say what would make it unusable.
    select 4, a.id, a.name, 'holds a standard on work either side of this'
      from ei.edge x
      join ei.expectation e
        on e.node_id = case when x.from_node = p_node then x.to_node else x.from_node end
      join ei.actor a on a.id = e.held_by
     where (x.from_node = p_node or x.to_node = p_node) and e.valid_to is null

    union all
    -- 5. the owner of the work this sits inside. Fit and threshold come from up here.
    select 5, a.id, a.name, 'answers for the work this sits inside'
      from ei.node_parent p
      join ei.node pn on pn.id = p.parent_id
      join ei.actor a on a.id = pn.owner_actor_id
     where p.child_id = p_node

    union all
    -- 6. last resort: the department lead. They may not know, but they know who does.
    select 6, a.id, a.name, 'leads the department this sits in'
      from ei.node n
      join ei.department d on d.id = n.department_id
      join ei.actor a on a.id = d.led_by
     where n.id = p_node
  )
  select c.id, c.name, c.basis
    from candidate c
    join ei.actor a on a.id = c.id
   -- an AI never holds a standard, and an external party is recorded but never placed
   -- in the client's structure — neither can be sent an interview link
   where a.actor_kind <> 'ai' and not a.is_external
   -- rank first, then the more senior of two equals, then the name. A tie broken at
   -- random would put a different person on the same gap each time the page loaded.
   order by c.rank,
            array_position(array['exec','lead','senior','mid','junior'], a.seniority)
              nulls last,
            c.name
   limit 1;
$$;

comment on function ei.who_would_know(uuid) is
  'The one person most likely to be able to close a gap at this node, and why them. '
  'A gap that cannot be attributed to a person is not actionable, and the fact that '
  'this returns nothing is itself the finding.';


-- ── the queue ─────────────────────────────────────────────────────────────────

-- the column list changes, so it is a drop rather than a replace
drop view if exists ei.v_gaps;

create view ei.v_gaps as
with rule as (
  select c.org_id, c.node_id, c.key, 'root_fit_missing'::text as rule,
         'What ambition does "' || c.name || '" ladder to, and what would make it the wrong one?' as question,
         'The root''s fit field is where ambition is stated. Without it nothing below inherits a constraint.'::text as why
    from ei.v_coverage c where c.is_root and not c.has_fit

  union all
  select c.org_id, c.node_id, c.key, 'no_expectations',
         'Who accepts "' || c.name || '", and what would make them send it back?',
         'No expectations and no holder. A node nobody can reject at is structure, not a node — or a real gap.'
    from ei.v_coverage c where c.expectations = 0 and not c.is_root

  union all
  select c.org_id, c.node_id, c.key, 'no_threshold',
         'How badly would it hurt if "' || c.name || '" were done adequately rather than well?',
         'No threshold captured. Without relative ranking there is no effort allocation.'
    from ei.v_coverage c where c.expectations > 0 and not c.has_threshold

  union all
  select c.org_id, c.node_id, c.key, 'contested_unowned',
         'Who is actually allowed to settle the disagreement at "' || c.name || '"?',
         'A contested expectation with no authorising edge. Nobody holds the decision, so it defaults to whoever is busiest.'
    from ei.v_coverage c
   where c.contested > 0
     and not exists (select 1 from ei.edge x
                      where x.to_node = c.node_id and x.edge_type = 'authorising')

  union all
  select e.org_id, n.id, n.key, 'not_testable',
         'What exactly must be true for "' || left(e.statement, 60) || '…" to be met?',
         'Stated but not testable, so not enforceable and not buildable against.'
    from ei.expectation e join ei.node n on n.id = e.node_id
   where e.testable is false and e.valid_to is null

  union all
  select c.org_id, c.node_id, c.key, 'single_holder',
         'Who else holds a view on "' || c.name || '" — and where would they disagree?',
         'One holder gives a plausible map; two or more give a confident one, plus the contested pairs.'
    from ei.v_coverage c where c.expectations > 0 and c.holders <= 1

  union all
  select c.org_id, c.node_id, c.key, 'unstructured_input',
         'Could "' || a.name || '" be supplied in a structured form instead?',
         'An unstructured input caps this node''s autonomy however clean the judgement is. The fix is procurement, not AI.'
    from ei.v_coverage c
    join ei.edge x on x.to_node = c.node_id
    join ei.asset a on a.id = x.asset_id
   where a.format = 'unstructured'

  union all
  select a.org_id, null::uuid, '—', 'orphan_asset',
         'Which step actually consumes "' || a.name || '", and what makes one unusable?',
         'The asset is recorded but flows along no edge, so nothing downstream can be scoped to it.'
    from ei.asset a
   where not exists (select 1 from ei.edge x where x.asset_id = a.id)

  union all
  select c.org_id, c.node_id, c.key, 'no_owner',
         'Who is accountable for "' || c.name || '" — not who does it, who answers for it?',
         'No owning actor. Work with no accountable owner is where standards quietly stop being enforced.'
    from ei.v_coverage c where c.owner is null and c.expectations > 0

  union all
  select c.org_id, c.node_id, c.key, 'single_department',
         'Does anyone outside that team hold a view on "' || c.name || '"?',
         'Every expectation here comes from one department. A cross-functional node mapped from one side produces a partial standard.'
    from ei.v_coverage c where c.expectations > 1 and c.holder_departments <= 1
)
select
  r.org_id,
  r.key,
  r.node_id,
  -- the node's own name, so a queue can be read without translating keys in your head
  coalesce(l.name, r.key)          as node_name,
  r.rule,
  r.question,
  r.why,
  coalesce(l.dependents, 0)        as dependents,
  coalesce(l.descendants, 0)       as descendants,
  coalesce(l.contested, 0)         as contested,
  coalesce(l.decision_unowned, false) as decision_unowned,
  coalesce(l.leverage, 0)          as leverage,
  w.actor_id                       as who_would_know_id,
  w.actor_name                     as who_would_know,
  w.basis                          as who_would_know_basis
from rule r
left join ei.v_node_leverage l on l.node_id = r.node_id
left join lateral ei.who_would_know(r.node_id) w on true;

comment on view ei.v_gaps is
  'What is not known that matters, ranked by structural leverage rather than by a '
  'priority somebody guessed, and each row naming who would know. Order by leverage '
  'desc; the components are there so the order can be checked.';

commit;
