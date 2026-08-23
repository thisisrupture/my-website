-- ei_invite_scoped_to_gaps
--
-- ei.invite.scope_note was free text: "the pitch process, end to end". It told the
-- agent roughly where to point itself and told the database nothing at all, so
-- "context specific" was a promise the schema could not keep — nothing could check
-- afterwards whether the gaps the link existed to close had actually closed.
--
-- A gap has no row of its own; ei.v_gaps is computed. Its identity is the pair
-- (node, rule), so that is what an invite records — plus the question as it stood when
-- the link was made. Storing the question text is deliberate: the graph moves under
-- the queue, and a person who opens the link a week later should be asked what they
-- were sent to answer, not whatever the queue happens to say that morning.

begin;

create table if not exists ei.invite_gap (
  token       text not null references ei.invite(token) on delete cascade,
  node_id     uuid references ei.node(id) on delete set null,
  -- the queue key, kept as text so the scope survives the node being renamed away or
  -- deleted. A dangling scope is recoverable; a silently empty one is not.
  node_key    text not null,
  rule        text not null,
  question    text not null,
  why         text,
  created_at  timestamptz not null default now(),
  primary key (token, node_key, rule)
);

create index if not exists invite_gap_node_idx on ei.invite_gap (node_id);

comment on table ei.invite_gap is
  'The gaps an invite exists to close. A scoped interview that cannot say which gaps '
  'it is scoped to is not scoped.';

-- what the interview page and the console both read
create view ei.v_invite_scope as
select
  i.token,
  i.org_id,
  count(g.*)::int                                   as gaps,
  count(*) filter (where open_now.hit is not null)::int as still_open,
  array_agg(g.question order by g.node_key, g.rule) filter (where g.question is not null)
                                                    as questions,
  array_agg(distinct g.node_key)                    as nodes
from ei.invite i
left join ei.invite_gap g on g.token = i.token
-- a gap is still open if the same (node, rule) is still in the queue
left join lateral (
  select 1 as hit from ei.v_gaps v
   where v.org_id = i.org_id and v.key = g.node_key and v.rule = g.rule
   limit 1
) open_now on true
group by i.token, i.org_id;

comment on view ei.v_invite_scope is
  'How many gaps a link was sent to close and how many are still in the queue. This is '
  'the only honest answer to "did that interview work".';

-- the free text goes. Anything worth saying is now a gap or is not scope.
alter table ei.invite drop column if exists scope_note;

commit;
