-- ei_arbiter_and_scope
--
-- Two defects, both found by running the Northwind fixture end to end
-- (tests/fixture-northwind, graded against docs/fixture-answer-key.md).
--
-- ── 1. decision_unowned was asking the wrong question ────────────────────────
--
-- It read: contested, and no authorising edge into the node. But an authorising edge
-- means *the work cannot proceed without a sign-off*, which is a different thing from
-- *somebody is able to settle an argument about the standard*. The two got conflated
-- because they both look like authority in the schema.
--
-- On the fixture that conflation was fatal. Three separate people say outright that
-- nobody settles the feasibility argument — "it just gets re-argued each time",
-- "whoever is more annoyed on the day". An unrelated quality gate on the preceding step
-- (Qualification authorises Feasibility to begin) satisfied the old test, so
-- `contested_unowned` fired zero times and the most important finding in the material
-- never reached the queue.
--
-- The right question is who could arbitrate. A node's **arbiter** is its owner — unless
-- the owner is themselves a party to the disagreement, because nobody arbitrates their
-- own argument. That is exactly the Northwind case: Ravi owns the feasibility pack and
-- is one of the two people disagreeing about what it must contain, so there is nobody
-- above the argument, and it has run for months as a result.
--
-- ── 2. coverage had no scope to report by ────────────────────────────────────
--
-- `ei.record_node` takes no department, so `node.department_id` is null for everything a
-- sweep writes. `v_depth_by_scope` therefore returned a single row called "(unassigned)"
-- and the per-area readiness call — which the skill's own report format requires — could
-- not be produced at all.
--
-- Fixed on the read side rather than by changing the write path: a node's scope is its
-- own department where one is set, and otherwise the department of the person who
-- answers for it. That is the truer definition anyway. Work belongs to whoever carries
-- it, and the owner is the field that records exactly that.

begin;

-- ── the arbiter ───────────────────────────────────────────────────────────────

create or replace view ei.v_node_leverage as
with recursive
downstream (root, node) as (
    select x.from_node, x.to_node from ei.edge x
  union
    select d.root, x.to_node from downstream d join ei.edge x on x.from_node = d.node
),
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
  -- Who could settle a disagreement here. The owner, unless the owner is one of the
  -- people disagreeing — you do not arbitrate your own argument.
  (c.contested > 0 and (
     n.owner_actor_id is null
     or exists (select 1 from ei.expectation e
                 where e.node_id = n.id and e.valid_to is null and e.contested
                   and n.owner_actor_id in (e.held_by, e.contested_with))
  ))                                                as decision_unowned,
  ( (select count(*) from downstream d where d.root = n.id)
  + (select count(*) from subtree   s where s.root = n.id)
  + case when c.contested > 0 then 3 else 0 end
  + case when c.contested > 0 and (
        n.owner_actor_id is null
        or exists (select 1 from ei.expectation e
                    where e.node_id = n.id and e.valid_to is null and e.contested
                      and n.owner_actor_id in (e.held_by, e.contested_with))
      ) then 3 else 0 end
  )::int                                            as leverage
from ei.node n
join ei.v_coverage c on c.node_id = n.id;

comment on view ei.v_node_leverage is
  'How much rides on each node: dependency reach, subtree size, contest, and whether '
  'anybody could settle a disagreement here. decision_unowned asks who could arbitrate, '
  'not who signs off — a gate on the work is not authority over the standard.';


-- ── the queue uses the same test ──────────────────────────────────────────────
-- The contested_unowned rule carried its own inline copy of the old authorising-edge
-- check. Two definitions of one idea is how they drift apart; it now reads the flag.

create or replace view ei.v_gaps as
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
  select l.org_id, l.node_id, l.key, 'contested_unowned',
         'Who is actually allowed to settle the disagreement at "' || l.name || '"?',
         'Two people disagree here and nobody is above the argument — either the work has no owner, or the owner is one of the people disagreeing. It gets re-argued instead of decided.'
    from ei.v_node_leverage l where l.decision_unowned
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


-- ── scope falls back to the owner's department ────────────────────────────────

create or replace view ei.v_depth_by_scope as
select
  coalesce(d.name, od.name, '(unassigned)')          as scope,
  c.org_id,
  count(*)                                           as known_nodes,
  sum(c.expectations)                                as expectations,
  round(100.0 * sum(c.has_output::int + c.has_process::int + c.has_fit::int
                  + c.has_threshold::int)::numeric
        / nullif(count(*) * 4, 0)::numeric)          as depth_pct,
  count(*) filter (where c.has_output and c.has_process
                     and c.has_fit and c.has_threshold) as nodes_fully_specified,
  count(*) filter (where c.holders >= 2)             as nodes_with_2plus_holders,
  count(*) filter (where c.holder_departments >= 2)  as nodes_seen_from_2plus_departments,
  count(*) filter (where c.owner is null)            as nodes_with_no_owner,
  sum(c.contested)                                   as contested
from ei.v_coverage c
join ei.node n on n.id = c.node_id
left join ei.department d  on d.id = n.department_id
-- a node the sweep wrote has no department of its own; it belongs to whoever answers
-- for it, which is the field that records exactly that
left join ei.actor own     on own.id = n.owner_actor_id
left join ei.department od on od.id = own.department_id
group by coalesce(d.name, od.name, '(unassigned)'), c.org_id;

comment on view ei.v_depth_by_scope is
  'Coverage per area. A node''s scope is its own department where set, otherwise the '
  'department of whoever answers for it — ei.record_node takes no department, so without '
  'the fallback every swept node lands in one bucket and the readiness call is impossible.';

commit;
