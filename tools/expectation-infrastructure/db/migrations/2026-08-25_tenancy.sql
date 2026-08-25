-- ei_tenancy
--
-- A read surface a client's own systems can be pointed at, scoped to one client, holding
-- no evidence and no Rupture thinking.
--
-- ── the problem ──────────────────────────────────────────────────────────────
--
-- Row-level security is switched on across `ei` and there are no policies at all, which
-- means the tables are closed to Supabase's public roles and wide open to the role the
-- app connects as — which bypasses RLS and can read every client. That is fine while the
-- database is one person's private instrument. It is disqualifying the moment anything
-- belonging to a client reads from it, which is the whole ambition.
--
-- Adding policies to `ei` alone would not be enough, because privacy here is not only
-- about which rows. It is about which *columns and tables*: `ei.evidence` holds verbatim
-- excerpts attributed to named people, `ei.passage` and `ei.document` hold material from
-- both folders including our own working notes, `ei.expectation.notes` holds our
-- commentary, and `ei.session_message` holds interview transcripts. None of that belongs
-- in front of a client's automation, whatever row it sits on.
--
-- ── the shape ────────────────────────────────────────────────────────────────
--
-- So the boundary is a separate schema, `ei_client`, holding scoped views and nothing
-- else. Every view filters on `ei.current_org()`, which reads a setting the connection
-- must set for itself:
--
--     set local ei.org_id = '…the client''s uuid…';
--
-- With no setting, every view returns zero rows. That is the correct default: a
-- misconfigured connection sees nothing rather than seeing everybody.
--
-- What is deliberately not in it: evidence, excerpts, passages, documents, sessions,
-- invites, expectation notes, org context, and any other client's anything. A client's
-- agent needs to know what binds a node and who to ask. It does not need to know who
-- said what about whom, and giving it that would make this database unshippable.

begin;

-- ── the scope of a connection ─────────────────────────────────────────────────

create or replace function ei.current_org() returns uuid
language sql stable as $$
  select nullif(current_setting('ei.org_id', true), '')::uuid
$$;

comment on function ei.current_org is
  'The client this connection is scoped to, from the ei.org_id setting. Null when unset, '
  'and every ei_client view returns nothing in that case — a connection that forgot to '
  'declare its scope must see nothing, not everything.';


-- ── consistency inside ei ─────────────────────────────────────────────────────
-- RLS is on across the schema with no policies, so these tables are closed to Supabase's
-- public roles. The two added on 25 August were left off; a table that is open because
-- somebody forgot is exactly the failure this is guarding against.

alter table ei.document  enable row level security;
alter table ei.passage   enable row level security;
alter table ei.invite_gap enable row level security;


-- ── the client-facing surface ─────────────────────────────────────────────────

create schema if not exists ei_client;

comment on schema ei_client is
  'Everything a client''s own systems may read, scoped to one client by ei.org_id. Views '
  'only. Nothing here exposes evidence, excerpts, documents, sessions or our own notes.';

create or replace view ei_client.node as
select
  n.id            as node_id,
  n.key,
  n.name,
  n.purpose,
  own.name        as owner,
  perf.name       as performed_by,
  d.name          as department,
  par.id          as parent_id,
  par.name        as parent_name
from ei.node n
left join ei.actor own      on own.id = n.owner_actor_id
left join ei.actor perf     on perf.id = n.performed_by
left join ei.department d   on d.id = n.department_id
left join ei.node_parent np on np.child_id = n.id
left join ei.node par       on par.id = np.parent_id
where n.org_id = ei.current_org();

create or replace view ei_client.binding as
select
  b.node_id,
  n.name          as node_name,
  b.kind,
  b.statement,
  b.criterion,
  b.band,
  b.testable,
  b.confidence,
  b.contested,
  b.held_by,
  b.contested_with,
  b.origin_node_name,
  b.inherited,
  b.distance,
  b.last_confirmed,
  b.freshness
from ei.node n
join lateral ei.binding(n.id) b on true
where n.org_id = ei.current_org();

comment on view ei_client.binding is
  'What must be satisfied at each node, inherited fit included. The statement and, where '
  'one exists, the machine-checkable criterion — never the note we wrote about it.';

create or replace view ei_client.autonomy as
select
  a.node_id, a.node_name, a.owner,
  a.effective_grade      as grade,
  a.effective_human_call as human_call,
  a.reasons,
  a.overridden,
  a.binding_expectations, a.outputs, a.outputs_with_criterion,
  a.outputs_without_criterion,
  a.contested_binding, a.stale_binding, a.unstructured_inputs, a.gates_in
from ei.v_autonomy a
where a.org_id = ei.current_org();

comment on view ei_client.autonomy is
  'How much autonomy each node supports and, when the answer is less than full, exactly '
  'why. An agent reads grade to decide whether to act and reasons to explain itself.';

create or replace view ei_client.threshold_context as
select node_id, node_name, parent_name, band, held_by, siblings, siblings_same_band
from ei.v_threshold_context
where org_id = ei.current_org();

create or replace view ei_client.dependency as
select
  x.id            as edge_id,
  x.from_node,
  src.name        as from_name,
  x.to_node,
  dst.name        as to_name,
  x.edge_type,
  a.name          as asset,
  a.format        as asset_format,
  x.confidence
from ei.edge x
join ei.node src on src.id = x.from_node
join ei.node dst on dst.id = x.to_node
left join ei.asset a on a.id = x.asset_id
where x.org_id = ei.current_org();

create or replace view ei_client.interrupt as
select
  n.id            as node_id,
  n.name          as node_name,
  r.reason,
  t.actor_name,
  t.basis
from ei.node n
cross join (values ('acceptance'), ('contested'), ('gate')) as r(reason)
join lateral ei.interrupt_target(n.id, r.reason) t on true
where n.org_id = ei.current_org();

comment on view ei_client.interrupt is
  'Who to stop and ask at each node, by the kind of decision. A null actor with a basis '
  'is an answer too: it means nobody in the graph is above the argument.';


-- ── the role ──────────────────────────────────────────────────────────────────
-- No login of its own: a client connection is granted this role and sets its scope. The
-- views are owned by the schema owner and read `ei` on the reader's behalf, so the reader
-- never needs — and never gets — a privilege on `ei` itself.

do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'ei_client_reader') then
    create role ei_client_reader nologin;
  end if;
end $$;

grant usage on schema ei_client to ei_client_reader;
grant select on all tables in schema ei_client to ei_client_reader;
alter default privileges in schema ei_client grant select on tables to ei_client_reader;

-- ei_client_reader is read-only and one client at a time: grant it to a connection, have
-- that connection run `set local ei.org_id`, and it sees that client's nodes, standards,
-- dependencies, autonomy grades and escalation targets — and nothing else, for anybody.
-- (Deliberately no COMMENT ON ROLE: role comments are cluster-level and need privileges
-- this migration should not assume it has.)

commit;
