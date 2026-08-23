-- F3 — the same person stored twice under a short and a full name.
--
-- Subjects start on first names and move to full names as the conversation warms up,
-- so "Priya" arrives at question 3 and "Priya Raman" at question 6. ei.actor_id matched
-- on the exact name only, so that is two rows. This is the finding that bites the
-- product hardest: two rows for one person means count(distinct held_by) overcounts and
-- tg_recompute_consensus reports agreement between somebody and themselves. Fake
-- divergence is worse than no divergence.
--
-- Matching is on WHOLE TOKENS, never substrings, so "Sam" finds "Sam Fletcher" and
-- leaves "Samantha Roe" alone.

create or replace function ei.name_tokens(p text)
returns text[] language sql immutable as $$
  select regexp_split_to_array(lower(btrim(coalesce(p,''))), '\s+')
$$;


-- Is `p_stored` the same person as `p_incoming`, one of them just shorter?
-- True when the shorter name's tokens are a leading run of the longer one's:
--   'Priya'       vs 'Priya Raman'        -> true
--   'Tom Okafor'  vs 'Tom Okafor'         -> true (but exact match catches that first)
--   'Sam'         vs 'Samantha Roe'       -> false, 'sam' <> 'samantha'
--   'Dan Ferris'  vs 'Dan Whitcombe'      -> false, second token differs
create or replace function ei.name_is_shorter_form(p_stored text, p_incoming text)
returns boolean language sql immutable as $$
  select case
    when a is null or b is null then false
    when array_length(a,1) = 0 or array_length(b,1) = 0 then false
    when array_length(a,1) >= array_length(b,1) then false
    else a = b[1:array_length(a,1)] end
  from (select ei.name_tokens(p_stored) a, ei.name_tokens(p_incoming) b) t
$$;


create or replace function ei.actor_id(p_org uuid, p_name text, p_kind text default 'person',
                                       p_email text default null)
returns uuid language plpgsql as $$
declare v uuid; v_name text; v_n int; v_other text;
begin
  v_name := btrim(coalesce(p_name,''));
  if v_name = '' then raise exception 'an actor needs a name'; end if;

  -- 1. the same name, spelled the same way
  select id into v from ei.actor
   where org_id = p_org and lower(name) = lower(v_name) limit 1;

  -- 2. the same mailbox. An email is identity; a name is a label for it.
  if v is null and p_email is not null then
    select id into v from ei.actor
     where org_id = p_org and lower(email) = lower(btrim(p_email)) limit 1;
  end if;

  -- 3. the same person under a shorter or longer form of the name
  if v is null then
    if array_length(ei.name_tokens(v_name), 1) = 1 then
      -- a bare first name: does exactly one person already start with it?
      select count(*), min(id::text) into v_n, v
        from ei.actor
       where org_id = p_org and (ei.name_tokens(name))[1] = lower(v_name);
      if v_n > 1 then
        select string_agg(name, ', ' order by name) into v_other from ei.actor
         where org_id = p_org and (ei.name_tokens(name))[1] = lower(v_name);
        raise exception '"%" is ambiguous here — could be %. Use the full name.',
                        v_name, v_other;
      end if;
      if v_n = 0 then v := null; end if;
    else
      -- a fuller name: adopt the row already stored under a shorter form of it, and
      -- keep the fuller name, because it is the one that disambiguates later.
      select count(*), min(id::text) into v_n, v
        from ei.actor
       where org_id = p_org and ei.name_is_shorter_form(name, v_name);
      if v_n = 1 then
        update ei.actor set name = v_name where id = v::uuid;
      else
        v := null;
      end if;
    end if;
  end if;

  if v is not null then
    update ei.actor set email = coalesce(email, nullif(btrim(p_email),'')) where id = v::uuid;
    update ei.actor set is_external = ei.is_external_email(p_org, email)
     where id = v::uuid and email is not null;
    return v::uuid;
  end if;

  insert into ei.actor (org_id, name, actor_kind, email, is_external)
  values (p_org, v_name, p_kind, nullif(btrim(p_email),''),
          ei.is_external_email(p_org, p_email))
  returning id into v;
  return v;
end $$;


-- ── backfill: fold duplicates that predate the fix ────────────────────────────
-- Every actor reference in the schema, moved in one place. org_context is the awkward
-- one: it carries a unique index per (org, key, holder), so folding two rows of the
-- same person can collide — the newer capture wins, which is the same rule
-- record_setup_item applies.

create or replace function ei.merge_actors(p_keep uuid, p_drop uuid)
returns text language plpgsql as $$
declare v_keep text; v_drop text; v_org uuid;
begin
  if p_keep = p_drop then return 'nothing to merge'; end if;
  select name, org_id into v_keep, v_org from ei.actor where id = p_keep;
  select name into v_drop from ei.actor where id = p_drop;
  if v_keep is null or v_drop is null then raise exception 'unknown actor'; end if;

  -- keep whatever detail the losing row had and the surviving one lacks
  update ei.actor k set job_title     = coalesce(k.job_title, d.job_title),
                        seniority     = coalesce(k.seniority, d.seniority),
                        department_id = coalesce(k.department_id, d.department_id),
                        reports_to    = coalesce(k.reports_to, d.reports_to),
                        email         = coalesce(k.email, d.email),
                        notes         = coalesce(k.notes, d.notes)
    from ei.actor d where k.id = p_keep and d.id = p_drop;

  update ei.expectation set held_by        = p_keep where held_by = p_drop;
  update ei.expectation set contested_with = p_keep where contested_with = p_drop;
  update ei.node        set performed_by   = p_keep where performed_by = p_drop;
  update ei.node        set owner_actor_id = p_keep where owner_actor_id = p_drop;
  update ei.department  set led_by         = p_keep where led_by = p_drop;
  update ei.actor       set reports_to     = p_keep where reports_to = p_drop;
  update ei.invite      set actor_id       = p_keep where actor_id = p_drop;
  update ei.session     set subject_role   = p_keep where subject_role = p_drop;

  delete from ei.org_context losing
   where losing.held_by = p_drop
     and exists (select 1 from ei.org_context kept
                  where kept.org_id = losing.org_id and kept.key = losing.key
                    and kept.held_by = p_keep and kept.captured_at >= losing.captured_at);
  delete from ei.org_context kept
   where kept.held_by = p_keep
     and exists (select 1 from ei.org_context losing
                  where losing.org_id = kept.org_id and losing.key = kept.key
                    and losing.held_by = p_drop and losing.captured_at > kept.captured_at);
  update ei.org_context set held_by = p_keep where held_by = p_drop;

  delete from ei.actor where id = p_drop;
  -- consensus is a trigger on expectation, and the updates above did not change
  -- node_id, so nudge the affected nodes
  update ei.expectation set held_by = held_by
   where org_id = v_org and node_id in (select node_id from ei.expectation
                                         where held_by = p_keep and node_id is not null);
  return format('merged ''%s'' into ''%s''', v_drop, v_keep);
end $$;


-- Duplicates still in the data, worst first. Read this before merging anything.
create or replace view ei.v_actor_duplicates as
  select s.org_id, o.name as org,
         s.id as short_id, s.name as short_name,
         l.id as long_id,  l.name as long_name,
         (select count(*) from ei.expectation e where e.held_by = s.id) as short_holds,
         (select count(*) from ei.expectation e where e.held_by = l.id) as long_holds
    from ei.actor s
    join ei.actor l on l.org_id = s.org_id and l.id <> s.id
                   and ei.name_is_shorter_form(s.name, l.name)
    join ei.org o on o.id = s.org_id
   order by o.name, s.name;
