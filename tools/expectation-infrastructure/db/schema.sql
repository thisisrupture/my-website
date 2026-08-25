-- ei schema — the whole contract in one file: tables, constraints, the ei.record_*
-- write path, the invariant triggers, the views and the seed rows.
--
-- Regenerate with ./dump_schema.sh after applying a migration.
--
-- Load it into a throwaway local Postgres to run the app without touching Supabase:
--     initdb -D /tmp/pg && pg_ctl -D /tmp/pg -o "-p 5432" start
--     createdb eitest && psql -d eitest -f db/schema.sql
--     DATABASE_URL="postgresql://postgres@127.0.0.1:5432/eitest" uvicorn app.main:app

set check_function_bodies = false;

do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'ei_client_reader') then
    create role ei_client_reader nologin;
  end if;
end $$;

--
-- PostgreSQL database dump
--

\restrict VZ8U6k6qdiFGfIgXaHe7SH3VhpKQUoVH16V0tbzdkD2ysTf5xluTNb31AATf09G

-- Dumped from database version 16.13 (Ubuntu 16.13-0ubuntu0.24.04.1)
-- Dumped by pg_dump version 16.13 (Ubuntu 16.13-0ubuntu0.24.04.1)

--
-- Name: ei; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA ei;

--
-- Name: ei_client; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA ei_client;

--
-- Name: SCHEMA ei_client; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON SCHEMA ei_client IS 'Everything a client''s own systems may read, scoped to one client by ei.org_id. Views only. Nothing here exposes evidence, excerpts, documents, sessions or our own notes.';

--
-- Name: actor_id(uuid, text, text, text); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.actor_id(p_org uuid, p_name text, p_kind text DEFAULT 'person'::text, p_email text DEFAULT NULL::text) RETURNS uuid
    LANGUAGE plpgsql
    AS $$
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

--
-- Name: actor_ref(uuid, text, uuid); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.actor_ref(p_org uuid, p_name text, p_session uuid DEFAULT NULL::uuid) RETURNS uuid
    LANGUAGE plpgsql
    AS $_$
declare v_clean text; v_bare text;
begin
  if p_name is null then return null; end if;

  v_bare := btrim(regexp_replace(p_name, '\s*\([^)]*\)', '', 'g'));
  if v_bare ~* '^(the\s+)?(subject|interviewee|respondent|me|myself|self)$' then
    return case when p_session is null then null
                else (select subject_role from ei.session where id = p_session) end;
  end if;

  v_clean := ei.clean_name(p_name);
  if v_clean is null then return null; end if;
  return ei.actor_id(p_org, v_clean);
end $_$;

--
-- Name: FUNCTION actor_ref(p_org uuid, p_name text, p_session uuid); Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON FUNCTION ei.actor_ref(p_org uuid, p_name text, p_session uuid) IS 'Optional actor reference: null when the string is not a name, the session subject
   when it is "Subject" or similar, otherwise find-or-create.';

--
-- Name: add_org_domain(uuid, text, boolean); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.add_org_domain(p_org_id uuid, p_domain text, p_primary boolean DEFAULT false) RETURNS text
    LANGUAGE plpgsql
    AS $$
declare v_dom text := ei.norm_domain(p_domain); v_owner text;
begin
  if v_dom is null then raise exception 'not a usable domain: %', p_domain; end if;
  select o.name into v_owner from ei.org_domain od join ei.org o on o.id = od.org_id
   where od.domain = v_dom;
  if v_owner is not null then
    if exists (select 1 from ei.org_domain where domain = v_dom and org_id = p_org_id) then
      return format('%s already on this org', v_dom);
    end if;
    raise exception 'domain % is already bound to %', v_dom, v_owner;
  end if;
  insert into ei.org_domain (domain, org_id, is_primary) values (v_dom, p_org_id, p_primary);
  return format('added %s', v_dom);
end $$;

--
-- Name: archetype_id(text); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.archetype_id(p_slug text) RETURNS uuid
    LANGUAGE sql STABLE
    AS $$
  select id from ei.archetype where slug = p_slug
$$;

--
-- Name: asset_id(uuid, text); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.asset_id(p_org uuid, p_name text) RETURNS uuid
    LANGUAGE plpgsql
    AS $$
declare v uuid;
begin
  if coalesce(btrim(p_name),'') = '' then return null; end if;
  select id into v from ei.asset where org_id = p_org and lower(name) = lower(btrim(p_name));
  if v is not null then return v; end if;
  insert into ei.asset (org_id, name, format) values (p_org, btrim(p_name), 'unstructured')
  returning id into v;
  return v;
end $$;

--
-- Name: attach_evidence(uuid, text, uuid, text, text, text, text, date, text, uuid); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.attach_evidence(p_org uuid, p_target_type text, p_target_id uuid, p_source_type text DEFAULT NULL::text, p_source_ref text DEFAULT NULL::text, p_source_label text DEFAULT NULL::text, p_excerpt text DEFAULT NULL::text, p_source_date date DEFAULT NULL::date, p_captured_by text DEFAULT NULL::text, p_session uuid DEFAULT NULL::uuid) RETURNS uuid
    LANGUAGE plpgsql
    AS $$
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

--
-- Name: attach_src(uuid, text, uuid, jsonb, uuid); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.attach_src(p_org uuid, p_target_type text, p_target_id uuid, p_src jsonb, p_session uuid DEFAULT NULL::uuid) RETURNS uuid
    LANGUAGE sql
    AS $$
  select ei.attach_evidence(
    p_org, p_target_type, p_target_id,
    p_src->>'type', p_src->>'ref', p_src->>'label', p_src->>'excerpt',
    nullif(p_src->>'date','')::date, p_src->>'by', p_session)
$$;

--
-- Name: binding(uuid); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.binding(p_node uuid) RETURNS TABLE(node_id uuid, expectation_id uuid, kind text, statement text, criterion text, band text, testable boolean, confidence text, contested boolean, held_by text, held_by_id uuid, contested_with text, origin_node_id uuid, origin_node_name text, inherited boolean, distance integer, last_confirmed date, freshness text)
    LANGUAGE sql STABLE
    AS $$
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

--
-- Name: FUNCTION binding(p_node uuid); Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON FUNCTION ei.binding(p_node uuid) IS 'Everything that must be satisfied at this node, inherited fit included, with holder, testability, contest and age. This is the call a system makes before acting: reading ei.expectation directly returns only what was authored here, which is not the same thing and is never the whole answer.';

--
-- Name: cite_passage(uuid, text, text, text, text); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.cite_passage(p_org uuid, p_source_ref text, p_excerpt text, p_locator text DEFAULT NULL::text, p_captured_by text DEFAULT NULL::text) RETURNS text
    LANGUAGE plpgsql
    AS $$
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

--
-- Name: FUNCTION cite_passage(p_org uuid, p_source_ref text, p_excerpt text, p_locator text, p_captured_by text); Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON FUNCTION ei.cite_passage(p_org uuid, p_source_ref text, p_excerpt text, p_locator text, p_captured_by text) IS 'Store one cited passage against an already-recorded document. Deduplicates on the exact text, so re-citing the same sentence in a later sweep is not a second passage.';

--
-- Name: clean_dept_name(text); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.clean_dept_name(p text) RETURNS text
    LANGUAGE sql IMMUTABLE
    AS $$
  select case
    when coalesce(p,'') ~* '\([^)]*(external|third.party|outsourced|agency|supplier|vendor)[^)]*\)'
      then null
    else ei.clean_name(p) end
$$;

--
-- Name: clean_name(text); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.clean_name(p text) RETURNS text
    LANGUAGE sql IMMUTABLE
    AS $_$
  -- Strip trailing parentheticals first: "Subject (acknowledges this as personal
  -- failure)" is the word "Subject" plus commentary, and the commentary is what makes
  -- it look like a name.
  with s as (select btrim(regexp_replace(coalesce(p,''), '\s*\([^)]*\)', '', 'g')) as v)
  select case
    when v = '' then null
    when length(v) > 48 then null                       -- prose, not a name
    when array_length(regexp_split_to_array(v, '\s+'), 1) > 5 then null
    -- two parties joined together. "Dan Whitcombe and BDM" is not a person, and it is
    -- not one of them either: shared accountability IS the absence of an owner, which
    -- is what we want the gap view to see.
    when v ~* '\s(and|or|&|\+|/)\s' or v ~ '/' then null
    -- a placeholder standing in for a person, on its own
    when v ~* '^(external|internal|client|customer|supplier|vendor|agency|role|person|staff)$' then null
    -- explicit absence. Prefix-anchored on a word boundary, so "Norman Fowler" and
    -- "Teams" are not caught by "no" and "team".
    when v ~* '^(no|none|nobody|not|n/?a|nil|tbc|tba|unknown|unnamed|unclear|unassigned|vacant|various|several|multiple|anyone|everyone|someone|somebody|shared|joint|others?|team)\y' then null
    -- prose about ownership rather than an owner
    when v ~* '(owner|accountable|responsible|unclear|unassigned|vacant|nobody)' then null
    else v end
  from s
$_$;

--
-- Name: FUNCTION clean_name(p text); Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON FUNCTION ei.clean_name(p text) IS 'Returns the name if the string is plausibly one, otherwise null. Used by every
   optional actor reference so that descriptive text never becomes a person.';

--
-- Name: create_org(text, text[], text); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.create_org(p_name text, p_domains text[], p_sector text DEFAULT NULL::text) RETURNS uuid
    LANGUAGE plpgsql
    AS $$
declare v_org uuid; v_dom text; v_first boolean := true;
begin
  if coalesce(btrim(p_name),'') = '' then raise exception 'an org needs a name'; end if;
  if p_domains is null or array_length(p_domains,1) is null then
    raise exception 'an org needs at least one domain — it is the resolution key';
  end if;
  insert into ei.org (name, sector) values (btrim(p_name), p_sector) returning id into v_org;
  foreach v_dom in array p_domains loop
    perform ei.add_org_domain(v_org, v_dom, v_first);
    v_first := false;
  end loop;
  return v_org;
end $$;

--
-- Name: current_org(); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.current_org() RETURNS uuid
    LANGUAGE sql STABLE
    AS $$
  select nullif(current_setting('ei.org_id', true), '')::uuid
$$;

--
-- Name: FUNCTION current_org(); Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON FUNCTION ei.current_org() IS 'The client this connection is scoped to, from the ei.org_id setting. Null when unset, and every ei_client view returns nothing in that case — a connection that forgot to declare its scope must see nothing, not everything.';

--
-- Name: dept_id(uuid, text, uuid); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.dept_id(p_org uuid, p_name text DEFAULT NULL::text, p_session uuid DEFAULT NULL::uuid) RETURNS uuid
    LANGUAGE plpgsql
    AS $$
declare v uuid; v_clean text;
begin
  v_clean := ei.clean_dept_name(p_name);
  if v_clean is null then
    return case when p_session is null then null else ei.session_dept(p_session) end;
  end if;
  select id into v from ei.department
   where org_id = p_org and lower(name) = lower(v_clean);
  if v is not null then return v; end if;
  insert into ei.department (org_id, name) values (p_org, v_clean) returning id into v;
  return v;
end $$;

--
-- Name: domain_of(text); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.domain_of(p_email text) RETURNS text
    LANGUAGE sql IMMUTABLE
    AS $$
  select ei.norm_domain(split_part(lower(btrim(coalesce(p_email,''))), '@', 2))
$$;

--
-- Name: enforce_human_holder(); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.enforce_human_holder() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
begin
  if new.held_by is not null
     and (select actor_kind from ei.actor where id = new.held_by) = 'ai' then
    raise exception 'expectation.held_by must not be an AI actor (AI performs, humans hold)';
  end if;
  return new;
end $$;

--
-- Name: find_node(uuid, text); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.find_node(p_org uuid, p_ref text) RETURNS uuid
    LANGUAGE sql STABLE
    AS $$
  select id from ei.node
   where org_id = p_org and (key = p_ref or lower(name) = lower(btrim(p_ref)))
   order by (key = p_ref) desc limit 1
$$;

--
-- Name: find_passage(uuid, text); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.find_passage(p_org uuid, p_query text) RETURNS TABLE(document_id uuid, title text, source_class text, locator text, excerpt text, source_ref text, rank real)
    LANGUAGE sql STABLE
    AS $$
  select d.id, d.title, d.source_class, p.locator, p.excerpt, d.source_ref,
         ts_rank(p.tsv, websearch_to_tsquery('english', p_query)) as rank
    from ei.passage p
    join ei.document d on d.id = p.document_id
   where p.org_id = p_org
     and p.tsv @@ websearch_to_tsquery('english', p_query)
   order by rank desc, d.title
$$;

--
-- Name: FUNCTION find_passage(p_org uuid, p_query text); Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON FUNCTION ei.find_passage(p_org uuid, p_query text) IS 'Search what has already been cited. This is the point of storing passages: the skill can find a sentence it has seen before instead of only quoting one it happens to be reading. Always check source_class before treating a hit as something the client said.';

--
-- Name: interrupt_target(uuid, text); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.interrupt_target(p_node uuid, p_reason text) RETURNS TABLE(actor_id uuid, actor_name text, basis text)
    LANGUAGE plpgsql STABLE
    AS $$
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

--
-- Name: FUNCTION interrupt_target(p_node uuid, p_reason text); Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON FUNCTION ei.interrupt_target(p_node uuid, p_reason text) IS 'Who to stop and ask, for the kind of decision being asked about. acceptance is the owner; gate is whoever signs off the authorising work; contested climbs past anyone who is party to the argument, because an arbiter who is one of the two disputants is how a disagreement gets re-argued for months instead of decided.';

--
-- Name: is_external_email(uuid, text); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.is_external_email(p_org_id uuid, p_email text) RETURNS boolean
    LANGUAGE sql STABLE
    AS $$
  select case
    when ei.domain_of(p_email) is null then false
    when exists (select 1 from ei.org_domain
                  where org_id = p_org_id and domain = ei.domain_of(p_email)) then false
    else true end
$$;

--
-- Name: merge_actors(uuid, uuid); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.merge_actors(p_keep uuid, p_drop uuid) RETURNS text
    LANGUAGE plpgsql
    AS $$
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

--
-- Name: name_is_shorter_form(text, text); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.name_is_shorter_form(p_stored text, p_incoming text) RETURNS boolean
    LANGUAGE sql IMMUTABLE
    AS $$
  select case
    when a is null or b is null then false
    when array_length(a,1) = 0 or array_length(b,1) = 0 then false
    when array_length(a,1) >= array_length(b,1) then false
    else a = b[1:array_length(a,1)] end
  from (select ei.name_tokens(p_stored) a, ei.name_tokens(p_incoming) b) t
$$;

--
-- Name: name_tokens(text); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.name_tokens(p text) RETURNS text[]
    LANGUAGE sql IMMUTABLE
    AS $$
  select regexp_split_to_array(lower(btrim(coalesce(p,''))), '\s+')
$$;

--
-- Name: next_node_key(uuid); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.next_node_key(p_org uuid) RETURNS text
    LANGUAGE sql STABLE
    AS $_$
  select 'n-' || lpad((coalesce(max(substring(key from 3)::int), 0) + 1)::text, 3, '0')
    from ei.node where org_id = p_org and key ~ '^n-[0-9]+$'
$_$;

--
-- Name: node_id(uuid, text); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.node_id(p_org uuid, p_ref text) RETURNS uuid
    LANGUAGE plpgsql STABLE
    AS $$
declare v uuid;
begin
  v := ei.find_node(p_org, p_ref);
  if v is null then
    raise exception 'unknown node "%" — record it first', p_ref;
  end if;
  return v;
end $$;

--
-- Name: norm_domain(text); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.norm_domain(p text) RETURNS text
    LANGUAGE sql IMMUTABLE
    AS $_$
  select nullif(
    regexp_replace(lower(btrim(coalesce(p,''))), '^(https?://)?(www\.)?|/.*$|^@', '', 'g'),
  '')
$_$;

--
-- Name: record_ai_use(uuid, uuid, text, boolean, boolean, date); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.record_ai_use(p_org uuid, p_session uuid, p_node text, p_sanctioned boolean DEFAULT NULL::boolean, p_visible_downstream boolean DEFAULT NULL::boolean, p_since date DEFAULT NULL::date) RETURNS text
    LANGUAGE plpgsql
    AS $$
declare v_node uuid;
begin
  v_node := ei.node_id(p_org, p_node);
  update ei.node set ai_use_sanctioned = coalesce(p_sanctioned, ai_use_sanctioned),
                     ai_use_visible_downstream = coalesce(p_visible_downstream,
                                                          ai_use_visible_downstream),
                     ai_use_since = coalesce(p_since, ai_use_since)
   where id = v_node;
  return format('recorded AI use at %s%s', p_node,
    case when p_visible_downstream is false
         then ' — shadow use: the receiver is applying expectations to work produced '
              || 'under conditions they do not know about' else '' end);
end $$;

--
-- Name: record_asset(uuid, uuid, text, text, text, text, jsonb); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.record_asset(p_org uuid, p_session uuid, p_name text, p_format text, p_asset_type text DEFAULT NULL::text, p_typical_location text DEFAULT NULL::text, p_src jsonb DEFAULT NULL::jsonb) RETURNS text
    LANGUAGE plpgsql
    AS $$
declare v uuid; v_existing boolean;
begin
  select id into v from ei.asset where org_id = p_org and lower(name) = lower(btrim(p_name));
  v_existing := v is not null;

  if v_existing then
    update ei.asset set format = p_format,
                        asset_type = coalesce(p_asset_type, asset_type),
                        typical_location = coalesce(p_typical_location, typical_location)
     where id = v;
  else
    insert into ei.asset (org_id, name, asset_type, format, typical_location)
    values (p_org, btrim(p_name), p_asset_type, p_format, p_typical_location)
    returning id into v;
  end if;

  perform ei.attach_src(p_org, 'asset', v, p_src, p_session);

  if v_existing then return format('updated asset ''%s'' (%s)', p_name, p_format); end if;
  return format('recorded asset ''%s'' (%s)%s', p_name, p_format,
    case when p_format = 'unstructured'
         then ' — unstructured input caps autonomy at any node consuming it' else '' end);
end $$;

--
-- Name: record_autonomy_override(uuid, text, text, text, text); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.record_autonomy_override(p_node uuid, p_grade text, p_human_call text, p_by text, p_why text DEFAULT NULL::text) RETURNS text
    LANGUAGE plpgsql
    AS $$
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

--
-- Name: FUNCTION record_autonomy_override(p_node uuid, p_grade text, p_human_call text, p_by text, p_why text); Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON FUNCTION ei.record_autonomy_override(p_node uuid, p_grade text, p_human_call text, p_by text, p_why text) IS 'Override a computed autonomy grade. The computed value is stored alongside, with who overrode it and why — an override that hides what the graph said is indistinguishable from the graph being wrong.';

--
-- Name: record_department(uuid, uuid, text, text, text, text, text); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.record_department(p_org uuid, p_session uuid, p_name text DEFAULT NULL::text, p_remit text DEFAULT NULL::text, p_objectives text DEFAULT NULL::text, p_led_by text DEFAULT NULL::text, p_parent text DEFAULT NULL::text) RETURNS text
    LANGUAGE plpgsql
    AS $$
declare v_dept uuid; v_leader uuid; v_parent uuid; v_name text;
begin
  v_dept := ei.dept_id(p_org, p_name, p_session);
  if v_dept is null then
    return 'ERROR: no department named and this session is not scoped to one';
  end if;
  v_leader := ei.actor_ref(p_org, p_led_by, p_session);
  v_parent := ei.dept_id(p_org, p_parent);
  if v_parent = v_dept then v_parent := null; end if;

  update ei.department set remit      = coalesce(p_remit, remit),
                           objectives = coalesce(p_objectives, objectives),
                           led_by     = coalesce(v_leader, led_by),
                           parent_id  = coalesce(v_parent, parent_id)
   where id = v_dept returning name into v_name;
  return format('recorded department ''%s''', v_name);
end $$;

--
-- Name: record_document(uuid, text, text, text, text, text, date, text, text); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.record_document(p_org uuid, p_title text, p_source_ref text, p_source_class text, p_location text DEFAULT NULL::text, p_mime text DEFAULT NULL::text, p_doc_date date DEFAULT NULL::date, p_authored_by text DEFAULT NULL::text, p_captured_by text DEFAULT NULL::text) RETURNS text
    LANGUAGE plpgsql
    AS $$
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

--
-- Name: FUNCTION record_document(p_org uuid, p_title text, p_source_ref text, p_source_class text, p_location text, p_mime text, p_doc_date date, p_authored_by text, p_captured_by text); Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON FUNCTION ei.record_document(p_org uuid, p_title text, p_source_ref text, p_source_class text, p_location text, p_mime text, p_doc_date date, p_authored_by text, p_captured_by text) IS 'Find-or-create a document by its source id. Refuses a document with no folder class, because a guess there decides whether every claim resting on it counts as evidence.';

--
-- Name: record_edge(uuid, uuid, text, text, text, text, text, text, jsonb); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.record_edge(p_org uuid, p_session uuid, p_from text, p_to text, p_edge_type text, p_asset text DEFAULT NULL::text, p_confidence text DEFAULT 'medium'::text, p_notes text DEFAULT NULL::text, p_src jsonb DEFAULT NULL::jsonb) RETURNS text
    LANGUAGE plpgsql
    AS $$
declare v_f uuid; v_t uuid; v_edge uuid;
begin
  v_f := ei.node_id(p_org, p_from);
  v_t := ei.node_id(p_org, p_to);
  if v_f = v_t then return 'ERROR: an edge cannot loop to the same node'; end if;

  select id into v_edge from ei.edge
   where from_node = v_f and to_node = v_t and edge_type = p_edge_type;
  if v_edge is not null then
    perform ei.attach_src(p_org, 'edge', v_edge, p_src, p_session);
    return format('edge %s -> %s already recorded', p_from, p_to);
  end if;

  insert into ei.edge (org_id, from_node, to_node, edge_type, asset_id, confidence, notes)
  values (p_org, v_f, v_t, p_edge_type,
          case when p_asset is null then null else ei.asset_id(p_org, p_asset) end,
          p_confidence, p_notes)
  returning id into v_edge;

  perform ei.attach_src(p_org, 'edge', v_edge, p_src, p_session);
  return format('recorded %s edge %s -> %s', p_edge_type, p_from, p_to);
end $$;

--
-- Name: record_expectation(uuid, uuid, text, text, text, text, text, boolean, text, boolean, text, text, text, jsonb, text); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.record_expectation(p_org uuid, p_session uuid, p_node text, p_kind text, p_statement text, p_held_by text, p_confidence text, p_volunteered boolean DEFAULT NULL::boolean, p_band text DEFAULT NULL::text, p_testable boolean DEFAULT NULL::boolean, p_archetype text DEFAULT NULL::text, p_contested_with text DEFAULT NULL::text, p_notes text DEFAULT NULL::text, p_src jsonb DEFAULT NULL::jsonb, p_criterion text DEFAULT NULL::text) RETURNS text
    LANGUAGE plpgsql
    AS $$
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

--
-- Name: record_framework(uuid, uuid, text, text, text); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.record_framework(p_org uuid, p_session uuid, p_node text, p_name text, p_description text DEFAULT NULL::text) RETURNS text
    LANGUAGE plpgsql
    AS $$
declare v_node uuid; v_fw uuid;
begin
  v_node := ei.node_id(p_org, p_node);
  select id into v_fw from ei.framework
   where org_id = p_org and lower(name) = lower(btrim(p_name));
  if v_fw is null then
    insert into ei.framework (org_id, name, description)
    values (p_org, btrim(p_name), p_description) returning id into v_fw;
  end if;
  insert into ei.node_framework (node_id, framework_id) values (v_node, v_fw)
  on conflict do nothing;
  return format('attached framework ''%s'' to %s', p_name, p_node);
end $$;

--
-- Name: record_node(uuid, uuid, text, text, text, text, text, text, jsonb); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.record_node(p_org uuid, p_session uuid, p_name text, p_purpose text DEFAULT NULL::text, p_performed_by text DEFAULT NULL::text, p_owner text DEFAULT NULL::text, p_parent text DEFAULT NULL::text, p_notes text DEFAULT NULL::text, p_src jsonb DEFAULT NULL::jsonb) RETURNS text
    LANGUAGE plpgsql
    AS $$
declare v_node uuid; v_key text; v_perf uuid; v_own uuid; v_parent uuid; v_verb text;
        v_note text := '';
begin
  v_perf := ei.actor_ref(p_org, p_performed_by, p_session);
  v_own  := ei.actor_ref(p_org, p_owner, p_session);
  v_node := ei.find_node(p_org, p_name);

  -- Say so, so the agent knows the owner did not land and can ask who answers for it
  -- rather than assuming it is recorded.
  if p_owner is not null and v_own is null then
    v_note := ' — no owner recorded: "' || left(p_owner, 40) ||
              '" does not name a person, so this node stays unowned';
  end if;

  if v_node is not null then
    update ei.node set purpose        = coalesce(p_purpose, purpose),
                       performed_by   = coalesce(v_perf, performed_by),
                       owner_actor_id = coalesce(v_own, owner_actor_id),
                       notes          = coalesce(p_notes, notes)
     where id = v_node returning key into v_key;
    v_verb := 'updated';
  else
    v_key := ei.next_node_key(p_org);
    insert into ei.node (org_id, key, name, purpose, performed_by, owner_actor_id, notes,
                         department_id, discovered_in_session, confidence)
    values (p_org, v_key, btrim(p_name), p_purpose, v_perf, v_own, p_notes,
            ei.session_dept(p_session), p_session, 'medium')
    returning id into v_node;
    v_verb := 'created';
  end if;

  if p_parent is not null then
    v_parent := ei.find_node(p_org, p_parent);
    if v_parent is not null and v_parent <> v_node then
      insert into ei.node_parent (child_id, parent_id) values (v_node, v_parent)
      on conflict do nothing;
    end if;
  end if;

  perform ei.attach_src(p_org, 'node', v_node, p_src, p_session);
  return format('%s node %s ''%s''%s', v_verb, v_key, p_name, v_note);
end $$;

--
-- Name: record_setup_item(uuid, uuid, text, text, text, text, text, boolean, jsonb); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.record_setup_item(p_org uuid, p_session uuid, p_key text, p_value text, p_confidence text DEFAULT 'medium'::text, p_held_by text DEFAULT NULL::text, p_source text DEFAULT 'client'::text, p_is_synthesis boolean DEFAULT false, p_src jsonb DEFAULT NULL::jsonb) RETURNS text
    LANGUAGE plpgsql
    AS $$
declare v_holder uuid; v_row uuid; v_distinct int;
begin
  if not exists (select 1 from ei.context_spec where key = p_key) then
    return format('ERROR: ''%s'' is not an audit item', p_key);
  end if;

  if p_held_by is not null then
    v_holder := ei.actor_id(p_org, p_held_by);
  elsif p_session is not null then
    select subject_role into v_holder from ei.session where id = p_session;
  end if;

  select id into v_row from ei.org_context
   where org_id = p_org and key = p_key and held_by is not distinct from v_holder;

  if v_row is not null then
    update ei.org_context set value = p_value, confidence = p_confidence,
                              source = p_source, is_synthesis = p_is_synthesis,
                              captured_at = now(), session_id = coalesce(p_session, session_id)
     where id = v_row;
  else
    insert into ei.org_context (org_id, key, value, source, confidence, held_by,
                                is_synthesis, session_id)
    values (p_org, p_key, p_value, p_source, p_confidence, v_holder, p_is_synthesis, p_session)
    returning id into v_row;
  end if;

  perform ei.attach_src(p_org, 'context', v_row, p_src, p_session);

  select count(distinct value) into v_distinct from ei.org_context
   where org_id = p_org and key = p_key and held_by is not null;

  if v_holder is null then
    return format('recorded ''%s'' with no holder — it is not attributable to anyone', p_key);
  elsif v_distinct > 1 then
    return format('recorded ''%s'' as this person''s belief — it differs from what someone '
                  'else said. Both are kept. Do not raise the discrepancy with them.', p_key);
  end if;
  return format('recorded ''%s'' as this person''s belief', p_key);
end $$;

--
-- Name: record_team_member(uuid, uuid, text, text, text, text, text, text); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.record_team_member(p_org uuid, p_session uuid, p_name text, p_job_title text DEFAULT NULL::text, p_department text DEFAULT NULL::text, p_reports_to text DEFAULT NULL::text, p_seniority text DEFAULT NULL::text, p_email text DEFAULT NULL::text) RETURNS text
    LANGUAGE plpgsql
    AS $$
declare v_actor uuid; v_dept uuid; v_mgr uuid; v_ext boolean; v_clean text;
        v_session_dept uuid; v_note text := '';
begin
  v_clean := ei.clean_name(p_name);
  if v_clean is null then
    return format('ERROR: "%s" is not a person. Record people by name; if nobody holds '
                  'the role, leave it unrecorded — an unfilled role is a finding.',
                  coalesce(p_name, '(nothing)'));
  end if;

  v_actor := ei.actor_id(p_org, v_clean, 'person', p_email);
  select is_external into v_ext from ei.actor where id = v_actor;

  if v_ext then
    update ei.actor set job_title = coalesce(p_job_title, job_title) where id = v_actor;
    return format('recorded %s as external to this org — noted, but not placed in its '
                  'structure', v_clean);
  end if;

  v_mgr := ei.actor_ref(p_org, p_reports_to, p_session);
  if v_mgr = v_actor then v_mgr := null; end if;

  -- an explicitly named department always wins
  v_dept := ei.dept_id(p_org, p_department);

  if v_dept is null and v_mgr is not null then
    v_session_dept := ei.session_dept(p_session);
    -- they report into this interview's area, either to the subject or to somebody
    -- already placed in it, so placing them here is inference from structure rather
    -- than from silence
    if v_mgr = (select subject_role from ei.session where id = p_session)
       or (v_session_dept is not null
           and (select department_id from ei.actor where id = v_mgr) = v_session_dept)
    then
      v_dept := v_session_dept;
    end if;
  end if;

  if v_dept is null then
    v_note := ' — no department recorded, so they are not placed in the structure yet';
  end if;

  update ei.actor set job_title     = coalesce(p_job_title, job_title),
                      department_id = coalesce(v_dept, department_id),
                      reports_to    = coalesce(v_mgr, reports_to),
                      seniority     = coalesce(p_seniority, seniority)
   where id = v_actor;

  return format('recorded %s%s%s', v_clean,
    case when v_mgr is null then '' else ', reporting to ' ||
         (select name from ei.actor where id = v_mgr) end,
    v_note);
end $$;

--
-- Name: record_workflow_fact(uuid, uuid, text, text, text, jsonb); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.record_workflow_fact(p_org uuid, p_session uuid, p_workflow text, p_key text, p_value text, p_src jsonb DEFAULT NULL::jsonb) RETURNS text
    LANGUAGE plpgsql
    AS $$
declare v_node uuid; v_id uuid;
begin
  v_node := ei.node_id(p_org, p_workflow);
  insert into ei.workflow_fact (org_id, node_id, key, value)
  values (p_org, v_node, p_key, p_value)
  on conflict (node_id, key) do update set value = excluded.value, captured_at = now()
  returning id into v_id;
  perform ei.attach_src(p_org, 'node', v_node, p_src, p_session);
  return format('recorded %s for %s', p_key, p_workflow);
end $$;

--
-- Name: resolve_org(text, text); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.resolve_org(p_domain text DEFAULT NULL::text, p_name text DEFAULT NULL::text) RETURNS TABLE(org_id uuid, org_name text, sector text, domains text[], match text, note text)
    LANGUAGE sql STABLE
    AS $$
  with d as (select ei.norm_domain(p_domain) as dom),
  cand as (
    select o.id, o.name, o.sector, 'domain'::text as match,
           'this domain is already bound to this org'::text as note
      from ei.org o join ei.org_domain od on od.org_id = o.id, d
     where d.dom is not null and od.domain = d.dom
    union all
    select o.id, o.name, o.sector, 'name_exact',
           'same name, but the domain is new — subsidiary, rebrand, or a different entity?'
      from ei.org o, d
     where p_name is not null and lower(o.name) = lower(btrim(p_name))
       and not exists (select 1 from ei.org_domain od
                        where od.org_id = o.id and d.dom is not null and od.domain = d.dom)
    union all
    select o.id, o.name, o.sector, 'name_partial',
           'similar name — check before creating a second org'
      from ei.org o, d
     where p_name is not null and length(btrim(p_name)) >= 4
       and lower(o.name) <> lower(btrim(p_name))
       and (position(lower(btrim(p_name)) in lower(o.name)) > 0
         or position(lower(o.name) in lower(btrim(p_name))) > 0)
  )
  select c.id, c.name, c.sector,
         (select coalesce(array_agg(od.domain order by od.is_primary desc, od.domain), '{}')
            from ei.org_domain od where od.org_id = c.id),
         c.match, c.note
    from (select distinct on (id) * from cand
           order by id, case match when 'domain' then 1 when 'name_exact' then 2 else 3 end) c
   order by case c.match when 'domain' then 1 when 'name_exact' then 2 else 3 end, c.name;
$$;

--
-- Name: session_dept(uuid); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.session_dept(p_session uuid) RETURNS uuid
    LANGUAGE sql STABLE
    AS $$
  select department_id from ei.session where id = p_session
$$;

--
-- Name: tg_recompute_consensus(); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.tg_recompute_consensus() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
declare v_node uuid;
begin
  if pg_trigger_depth() > 1 then return null; end if;
  v_node := coalesce(new.node_id, old.node_id);
  if v_node is null then return null; end if;

  update ei.expectation e set consensus = h.c
    from (select case when count(distinct held_by) >= 3 then 'high'
                      when count(distinct held_by) =  2 then 'medium'
                      else 'single' end as c
            from ei.expectation
           where node_id = v_node and valid_to is null) h
   where e.node_id = v_node and e.valid_to is null
     and e.consensus is distinct from h.c;
  return null;
end $$;

--
-- Name: who_would_know(uuid); Type: FUNCTION; Schema: ei; Owner: -
--

CREATE FUNCTION ei.who_would_know(p_node uuid) RETURNS TABLE(actor_id uuid, actor_name text, basis text)
    LANGUAGE sql STABLE
    AS $$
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

--
-- Name: FUNCTION who_would_know(p_node uuid); Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON FUNCTION ei.who_would_know(p_node uuid) IS 'The one person most likely to be able to close a gap at this node, and why them. A gap that cannot be attributed to a person is not actionable, and the fact that this returns nothing is itself the finding.';

--
-- Name: actor; Type: TABLE; Schema: ei; Owner: -
--

CREATE TABLE ei.actor (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    org_id uuid NOT NULL,
    name text NOT NULL,
    actor_kind text NOT NULL,
    is_external boolean DEFAULT false NOT NULL,
    notes text,
    department_id uuid,
    job_title text,
    seniority text,
    is_top_performer boolean,
    reports_to uuid,
    email text,
    CONSTRAINT actor_kind_check CHECK ((actor_kind = ANY (ARRAY['person'::text, 'role'::text, 'team'::text, 'ai'::text]))),
    CONSTRAINT actor_seniority_check CHECK ((seniority = ANY (ARRAY['junior'::text, 'mid'::text, 'senior'::text, 'lead'::text, 'exec'::text])))
);

--
-- Name: archetype; Type: TABLE; Schema: ei; Owner: -
--

CREATE TABLE ei.archetype (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    slug text NOT NULL,
    kind text,
    pattern_statement text NOT NULL,
    sector text,
    notes text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT archetype_kind_check CHECK ((kind = ANY (ARRAY['output'::text, 'process'::text, 'fit'::text, 'threshold'::text])))
);

--
-- Name: archetype_example; Type: TABLE; Schema: ei; Owner: -
--

CREATE TABLE ei.archetype_example (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    org_id uuid NOT NULL,
    archetype_id uuid NOT NULL,
    illustration text NOT NULL,
    node_id uuid,
    expectation_id uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);

--
-- Name: asset; Type: TABLE; Schema: ei; Owner: -
--

CREATE TABLE ei.asset (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    org_id uuid,
    library_id uuid,
    name text NOT NULL,
    asset_type text,
    format text,
    typical_location text,
    CONSTRAINT asset_format_check CHECK ((format = ANY (ARRAY['structured'::text, 'semi'::text, 'unstructured'::text])))
);

--
-- Name: asset_library; Type: TABLE; Schema: ei; Owner: -
--

CREATE TABLE ei.asset_library (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    slug text NOT NULL,
    name text NOT NULL,
    sector text,
    notes text
);

--
-- Name: context_spec; Type: TABLE; Schema: ei; Owner: -
--

CREATE TABLE ei.context_spec (
    key text NOT NULL,
    ord integer NOT NULL,
    label text NOT NULL,
    why text NOT NULL,
    required boolean DEFAULT true NOT NULL,
    stage integer,
    stage_name text,
    section text
);

--
-- Name: COLUMN context_spec.stage; Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON COLUMN ei.context_spec.stage IS 'Focused Acceleration Model stage, 1 to 5.';

--
-- Name: COLUMN context_spec.section; Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON COLUMN ei.context_spec.section IS 'The part of the audit conversation this item belongs to. Several sections can sit
   inside one stage — "Your area" and "Your team" are both asked while stages 2 and 3
   are being covered.';

--
-- Name: department; Type: TABLE; Schema: ei; Owner: -
--

CREATE TABLE ei.department (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    org_id uuid NOT NULL,
    name text NOT NULL,
    parent_id uuid,
    remit text,
    notes text,
    objectives text,
    led_by uuid
);

--
-- Name: derived_draft; Type: TABLE; Schema: ei; Owner: -
--

CREATE TABLE ei.derived_draft (
    node_id uuid NOT NULL,
    autonomy jsonb,
    human_call text,
    computed boolean DEFAULT false NOT NULL,
    notes text
);

--
-- Name: document; Type: TABLE; Schema: ei; Owner: -
--

CREATE TABLE ei.document (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    org_id uuid NOT NULL,
    source_ref text NOT NULL,
    title text NOT NULL,
    source_class text NOT NULL,
    mime text,
    location text,
    authored_by text,
    doc_date date,
    added_by text,
    added_at timestamp with time zone DEFAULT now() NOT NULL,
    last_seen_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT document_source_class_check CHECK ((source_class = ANY (ARRAY['client'::text, 'rupture'::text])))
);

--
-- Name: TABLE document; Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON TABLE ei.document IS 'A document the sweep has drawn on. One row per file, keyed on the source system''s stable id, so a passage and an evidence row point at the same thing. The file itself stays where the client put it; this records that it exists, which folder it came from and therefore whether it is evidence or our own thinking.';

--
-- Name: COLUMN document.source_ref; Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON COLUMN ei.document.source_ref IS 'The source system''s stable id — a Drive file id. Matches ei.evidence.source_ref on rows whose source_type is document, which is what joins a citation to its document.';

--
-- Name: COLUMN document.source_class; Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON COLUMN ei.document.source_class IS 'client = their artefact, evidence. rupture = our thinking about them, never evidence of what they believe. There is deliberately no third value: a document that belongs to neither folder is a question for Kristian, not a row.';

--
-- Name: COLUMN document.authored_by; Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON COLUMN ei.document.authored_by IS 'Whoever the document says wrote it, as free text. Not an actor: a document author is often outside the client and putting them through ei.actor_id would place them in the org chart. Attribution of a belief is the expectation''s job, not the file''s.';

--
-- Name: edge; Type: TABLE; Schema: ei; Owner: -
--

CREATE TABLE ei.edge (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    org_id uuid NOT NULL,
    from_node uuid NOT NULL,
    to_node uuid NOT NULL,
    edge_type text NOT NULL,
    asset_id uuid,
    confidence text,
    notes text,
    CONSTRAINT edge_check CHECK ((from_node <> to_node)),
    CONSTRAINT edge_confidence_check CHECK ((confidence = ANY (ARRAY['high'::text, 'medium'::text, 'low'::text]))),
    CONSTRAINT edge_edge_type_check CHECK ((edge_type = ANY (ARRAY['informational'::text, 'authorising'::text, 'constraining'::text, 'temporal'::text])))
);

--
-- Name: evidence; Type: TABLE; Schema: ei; Owner: -
--

CREATE TABLE ei.evidence (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    org_id uuid NOT NULL,
    target_type text NOT NULL,
    target_id uuid NOT NULL,
    source_type text,
    excerpt text,
    session_id uuid,
    captured_at timestamp with time zone DEFAULT now() NOT NULL,
    source_ref text,
    source_label text,
    source_date date,
    captured_by text,
    CONSTRAINT evidence_source_type_check CHECK ((source_type = ANY (ARRAY['interview'::text, 'artefact'::text, 'observation'::text, 'document'::text, 'email'::text, 'recording'::text, 'desk-research'::text, 'note'::text]))),
    CONSTRAINT evidence_target_type_check CHECK ((target_type = ANY (ARRAY['expectation'::text, 'edge'::text, 'node'::text, 'asset'::text, 'context'::text, 'actor'::text])))
);

--
-- Name: expectation; Type: TABLE; Schema: ei; Owner: -
--

CREATE TABLE ei.expectation (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    org_id uuid NOT NULL,
    target_type text NOT NULL,
    node_id uuid,
    asset_id uuid,
    framework_id uuid,
    kind text NOT NULL,
    statement text NOT NULL,
    band text,
    held_by uuid,
    archetype_id uuid,
    origin text DEFAULT 'captured'::text NOT NULL,
    testable boolean,
    confidence text,
    consensus text,
    contested boolean DEFAULT false NOT NULL,
    contested_with uuid,
    session_id uuid,
    volunteered boolean,
    valid_from date DEFAULT CURRENT_DATE NOT NULL,
    valid_to date,
    notes text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    criterion text,
    CONSTRAINT expectation_confidence_check CHECK ((confidence = ANY (ARRAY['high'::text, 'medium'::text, 'low'::text]))),
    CONSTRAINT expectation_consensus_check CHECK ((consensus = ANY (ARRAY['high'::text, 'medium'::text, 'low'::text, 'single'::text]))),
    CONSTRAINT expectation_criterion_scope CHECK (((criterion IS NULL) OR ((kind = 'output'::text) AND testable))),
    CONSTRAINT expectation_kind_check CHECK ((kind = ANY (ARRAY['output'::text, 'process'::text, 'fit'::text, 'threshold'::text]))),
    CONSTRAINT expectation_origin_check CHECK ((origin = ANY (ARRAY['captured'::text, 'authored'::text, 'composed'::text]))),
    CONSTRAINT expectation_target_type_check CHECK ((target_type = ANY (ARRAY['node'::text, 'asset'::text, 'framework'::text]))),
    CONSTRAINT one_target CHECK ((((((node_id IS NOT NULL))::integer + ((asset_id IS NOT NULL))::integer) + ((framework_id IS NOT NULL))::integer) = 1))
);

--
-- Name: COLUMN expectation.criterion; Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON COLUMN ei.expectation.criterion IS 'What must be true for this standard to be met, written so a machine can check it. Output expectations only, and only where testable is already true: fit is judgement by nature, threshold is relative, and process cannot be checked from the artefact.';

--
-- Name: framework; Type: TABLE; Schema: ei; Owner: -
--

CREATE TABLE ei.framework (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    org_id uuid,
    name text NOT NULL,
    description text,
    steps text
);

--
-- Name: house_domain; Type: TABLE; Schema: ei; Owner: -
--

CREATE TABLE ei.house_domain (
    domain text NOT NULL
);

--
-- Name: invite; Type: TABLE; Schema: ei; Owner: -
--

CREATE TABLE ei.invite (
    token text NOT NULL,
    org_id uuid NOT NULL,
    department_id uuid,
    actor_id uuid,
    session_id uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    opened_at timestamp with time zone,
    completed_at timestamp with time zone,
    revoked boolean DEFAULT false NOT NULL
);

--
-- Name: invite_gap; Type: TABLE; Schema: ei; Owner: -
--

CREATE TABLE ei.invite_gap (
    token text NOT NULL,
    node_id uuid,
    node_key text NOT NULL,
    rule text NOT NULL,
    question text NOT NULL,
    why text,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);

--
-- Name: TABLE invite_gap; Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON TABLE ei.invite_gap IS 'The gaps an invite exists to close. A scoped interview that cannot say which gaps it is scoped to is not scoped.';

--
-- Name: node; Type: TABLE; Schema: ei; Owner: -
--

CREATE TABLE ei.node (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    org_id uuid NOT NULL,
    key text NOT NULL,
    name text NOT NULL,
    performed_by uuid,
    ai_use_sanctioned boolean,
    ai_use_visible_downstream boolean,
    ai_use_since date,
    confidence text,
    notes text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    owner_actor_id uuid,
    purpose text,
    department_id uuid,
    discovered_in_session uuid,
    CONSTRAINT node_confidence_check CHECK ((confidence = ANY (ARRAY['high'::text, 'medium'::text, 'low'::text])))
);

--
-- Name: node_framework; Type: TABLE; Schema: ei; Owner: -
--

CREATE TABLE ei.node_framework (
    node_id uuid NOT NULL,
    framework_id uuid NOT NULL
);

--
-- Name: node_parent; Type: TABLE; Schema: ei; Owner: -
--

CREATE TABLE ei.node_parent (
    child_id uuid NOT NULL,
    parent_id uuid NOT NULL,
    CONSTRAINT node_parent_check CHECK ((child_id <> parent_id))
);

--
-- Name: org; Type: TABLE; Schema: ei; Owner: -
--

CREATE TABLE ei.org (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    sector text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    ambition text,
    isolation text DEFAULT 'shared'::text NOT NULL,
    recording_tag text,
    client_folder_id text,
    working_folder_id text,
    CONSTRAINT org_isolation_check CHECK ((isolation = ANY (ARRAY['shared'::text, 'schema'::text, 'project'::text])))
);

--
-- Name: COLUMN org.recording_tag; Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON COLUMN ei.org.recording_tag IS 'The token to look for in a recording title when scoping a sweep to this client. Recordings carry no domain, so this is the substitute — set by hand, matched with list_files(query = ...), and unique across orgs because a tag that matches two clients files one company''s calls under another.';

--
-- Name: COLUMN org.client_folder_id; Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON COLUMN ei.org.client_folder_id IS 'Drive folder id of this client''s "Shared by client" folder — their artefacts, which are evidence. The Drive equivalent of recording_tag: set by hand, so provenance is a fact about where a file sits rather than a guess from what it says.';

--
-- Name: COLUMN org.working_folder_id; Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON COLUMN ei.org.working_folder_id IS 'Drive folder id of the "Rupture working" folder — our thinking about this client. Citable, but never as something the client said.';

--
-- Name: org_context; Type: TABLE; Schema: ei; Owner: -
--

CREATE TABLE ei.org_context (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    org_id uuid NOT NULL,
    key text NOT NULL,
    value text,
    source text,
    confidence text,
    captured_at timestamp with time zone DEFAULT now() NOT NULL,
    held_by uuid,
    is_synthesis boolean DEFAULT false NOT NULL,
    session_id uuid,
    CONSTRAINT org_context_confidence_check CHECK ((confidence = ANY (ARRAY['high'::text, 'medium'::text, 'low'::text]))),
    CONSTRAINT org_context_source_check CHECK ((source = ANY (ARRAY['client'::text, 'desk-research'::text, 'inferred'::text, 'assumed'::text])))
);

--
-- Name: org_domain; Type: TABLE; Schema: ei; Owner: -
--

CREATE TABLE ei.org_domain (
    domain text NOT NULL,
    org_id uuid NOT NULL,
    is_primary boolean DEFAULT false NOT NULL,
    added_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT org_domain_shape CHECK (((domain = lower(domain)) AND (domain !~~ '%@%'::text) AND (POSITION(('.'::text) IN (domain)) > 0)))
);

--
-- Name: passage; Type: TABLE; Schema: ei; Owner: -
--

CREATE TABLE ei.passage (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    org_id uuid NOT NULL,
    document_id uuid NOT NULL,
    excerpt text NOT NULL,
    locator text,
    captured_by text,
    captured_at timestamp with time zone DEFAULT now() NOT NULL,
    tsv tsvector GENERATED ALWAYS AS (to_tsvector('english'::regconfig, excerpt)) STORED,
    CONSTRAINT passage_is_a_passage CHECK (((length(excerpt) >= 1) AND (length(excerpt) <= 2000)))
);

--
-- Name: TABLE passage; Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON TABLE ei.passage IS 'The parts of a document the map actually rests on. Only what was cited: if nobody quoted it, the file is one click away in Drive and does not need a copy here.';

--
-- Name: COLUMN passage.locator; Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON COLUMN ei.passage.locator IS 'Where in the document, in whatever form the document offers: a page, a heading, a row. It is what makes a citation checkable by somebody who was not there.';

--
-- Name: CONSTRAINT passage_is_a_passage ON passage; Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON CONSTRAINT passage_is_a_passage ON ei.passage IS 'A passage is a sentence and enough around it to be fair. Two thousand characters is well past that, and comfortably short of a document pasted in whole — which is the thing this table exists not to hold.';

--
-- Name: session; Type: TABLE; Schema: ei; Owner: -
--

CREATE TABLE ei.session (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    org_id uuid NOT NULL,
    subject_role uuid,
    conducted_at date DEFAULT CURRENT_DATE NOT NULL,
    question_count integer,
    calibration_result text DEFAULT 'not_run'::text NOT NULL,
    notes text,
    department_id uuid,
    CONSTRAINT session_calibration_result_check CHECK ((calibration_result = ANY (ARRAY['passed'::text, 'failed'::text, 'not_run'::text])))
);

--
-- Name: session_message_id_seq; Type: SEQUENCE; Schema: ei; Owner: -
--

CREATE SEQUENCE ei.session_message_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

--
-- Name: session_message; Type: TABLE; Schema: ei; Owner: -
--

CREATE TABLE ei.session_message (
    id bigint DEFAULT nextval('ei.session_message_id_seq'::regclass) NOT NULL,
    session_id uuid NOT NULL,
    role text NOT NULL,
    content text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT session_message_role_check CHECK ((role = ANY (ARRAY['user'::text, 'assistant'::text])))
);

--
-- Name: v_actor_duplicates; Type: VIEW; Schema: ei; Owner: -
--

CREATE VIEW ei.v_actor_duplicates AS
 SELECT s.org_id,
    o.name AS org,
    s.id AS short_id,
    s.name AS short_name,
    l.id AS long_id,
    l.name AS long_name,
    ( SELECT count(*) AS count
           FROM ei.expectation e
          WHERE (e.held_by = s.id)) AS short_holds,
    ( SELECT count(*) AS count
           FROM ei.expectation e
          WHERE (e.held_by = l.id)) AS long_holds
   FROM ((ei.actor s
     JOIN ei.actor l ON (((l.org_id = s.org_id) AND (l.id <> s.id) AND ei.name_is_shorter_form(s.name, l.name))))
     JOIN ei.org o ON ((o.id = s.org_id)))
  ORDER BY o.name, s.name;

--
-- Name: v_node_autonomy; Type: VIEW; Schema: ei; Owner: -
--

CREATE VIEW ei.v_node_autonomy AS
 WITH b AS (
         SELECT n.id AS node_id,
            n.org_id,
            n.name,
            n.owner_actor_id,
            bd.kind,
            bd.testable,
            bd.criterion,
            bd.contested,
            bd.freshness,
            bd.inherited
           FROM (ei.node n
             LEFT JOIN LATERAL ei.binding(n.id) bd(node_id, expectation_id, kind, statement, criterion, band, testable, confidence, contested, held_by, held_by_id, contested_with, origin_node_id, origin_node_name, inherited, distance, last_confirmed, freshness) ON (true))
        ), agg AS (
         SELECT b.node_id,
            b.org_id,
            b.name,
            b.owner_actor_id,
            count(b.kind) AS binding_expectations,
            count(*) FILTER (WHERE (b.kind = 'output'::text)) AS outputs,
            count(*) FILTER (WHERE ((b.kind = 'output'::text) AND (b.testable IS NOT TRUE))) AS outputs_not_testable,
            count(*) FILTER (WHERE ((b.kind = 'output'::text) AND (b.criterion IS NOT NULL))) AS outputs_with_criterion,
            count(*) FILTER (WHERE ((b.kind = 'output'::text) AND (b.criterion IS NULL))) AS outputs_without_criterion,
            count(*) FILTER (WHERE ((b.kind = 'fit'::text) AND (b.testable IS NOT TRUE))) AS fit_judgement,
            count(*) FILTER (WHERE (b.kind = 'fit'::text)) AS fits,
            count(*) FILTER (WHERE b.contested) AS contested_binding,
            count(*) FILTER (WHERE (b.freshness = 'stale'::text)) AS stale_binding
           FROM b
          GROUP BY b.node_id, b.org_id, b.name, b.owner_actor_id
        ), inputs AS (
         SELECT x.to_node AS node_id,
            (count(*) FILTER (WHERE (a.format = 'unstructured'::text)))::integer AS unstructured_inputs,
            (count(*) FILTER (WHERE (x.edge_type = 'authorising'::text)))::integer AS gates_in
           FROM (ei.edge x
             LEFT JOIN ei.asset a ON ((a.id = x.asset_id)))
          GROUP BY x.to_node
        )
 SELECT g.node_id,
    g.org_id,
    g.name AS node_name,
    own.name AS owner,
    g.binding_expectations,
    g.outputs,
    g.outputs_not_testable,
    g.outputs_with_criterion,
    g.outputs_without_criterion,
    g.fit_judgement,
    g.contested_binding,
    g.stale_binding,
    COALESCE(i.unstructured_inputs, 0) AS unstructured_inputs,
    COALESCE(i.gates_in, 0) AS gates_in,
        CASE
            WHEN ((g.binding_expectations = 0) OR (g.outputs = 0)) THEN 'unmapped'::text
            WHEN ((g.outputs_not_testable > 0) OR (g.fit_judgement > 0)) THEN 'human_only'::text
            WHEN ((g.contested_binding > 0) OR (COALESCE(i.unstructured_inputs, 0) > 0) OR (g.owner_actor_id IS NULL) OR (g.stale_binding > 0) OR (g.outputs_without_criterion > 0) OR (COALESCE(i.gates_in, 0) > 0)) THEN 'assist'::text
            ELSE 'autonomous'::text
        END AS grade,
    array_remove(ARRAY[
        CASE
            WHEN (g.binding_expectations = 0) THEN 'nothing is recorded as binding here'::text
            ELSE NULL::text
        END,
        CASE
            WHEN ((g.outputs = 0) AND (g.binding_expectations > 0)) THEN 'no output expectation — nothing states what the thing must be'::text
            ELSE NULL::text
        END,
        CASE
            WHEN (g.outputs_not_testable > 0) THEN (g.outputs_not_testable || ' output standard(s) nobody can fail against'::text)
            ELSE NULL::text
        END,
        CASE
            WHEN (g.fit_judgement > 0) THEN (g.fit_judgement || ' inherited constraint(s) that are judgement, not tests'::text)
            ELSE NULL::text
        END,
        CASE
            WHEN (g.contested_binding > 0) THEN (g.contested_binding || ' contested standard(s) — no settled answer to work to'::text)
            ELSE NULL::text
        END,
        CASE
            WHEN (COALESCE(i.unstructured_inputs, 0) > 0) THEN (i.unstructured_inputs || ' unstructured input(s) capping what can be relied on'::text)
            ELSE NULL::text
        END,
        CASE
            WHEN (g.owner_actor_id IS NULL) THEN 'no owner, so nobody can accept or reject the result'::text
            ELSE NULL::text
        END,
        CASE
            WHEN (g.stale_binding > 0) THEN (g.stale_binding || ' standard(s) not confirmed in over a year'::text)
            ELSE NULL::text
        END,
        CASE
            WHEN (COALESCE(i.gates_in, 0) > 0) THEN 'a sign-off gates this work'::text
            ELSE NULL::text
        END,
        CASE
            WHEN (g.outputs_without_criterion > 0) THEN (g.outputs_without_criterion || ' output standard(s) with no written test — a machine cannot check its own work against a sentence'::text)
            ELSE NULL::text
        END], NULL::text) AS reasons,
        CASE
            WHEN ((g.binding_expectations = 0) OR (g.outputs = 0)) THEN 'Do not act. Nothing here states what the output must be.'::text
            WHEN ((g.outputs_not_testable > 0) OR (g.fit_judgement > 0)) THEN 'A human decides acceptance here: what binds this work is judgement, not a test.'::text
            WHEN (g.contested_binding > 0) THEN 'Two people hold different standards here and nobody has settled it. Ask the arbiter before acting, not after.'::text
            WHEN (g.owner_actor_id IS NULL) THEN 'Nobody answers for this work, so nobody can accept the result. Find the owner first.'::text
            WHEN (COALESCE(i.gates_in, 0) > 0) THEN 'A sign-off gates this work. Produce, then stop at the gate.'::text
            WHEN (COALESCE(i.unstructured_inputs, 0) > 0) THEN 'The inputs are unstructured, so the output is only as good as the reading. A human should check it before it is relied on.'::text
            WHEN (g.stale_binding > 0) THEN 'The standards here have not been confirmed in over a year. Re-check before treating them as current.'::text
            WHEN (g.outputs_without_criterion > 0) THEN 'The standard here is testable but the test is not written down, so a person has to be the one checking. Writing the criterion is what changes that.'::text
            ELSE 'The standards here are testable, the inputs are structured, and someone can accept the result.'::text
        END AS human_call
   FROM ((agg g
     LEFT JOIN ei.actor own ON ((own.id = g.owner_actor_id)))
     LEFT JOIN inputs i ON ((i.node_id = g.node_id)));

--
-- Name: VIEW v_node_autonomy; Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON VIEW ei.v_node_autonomy IS 'How much autonomy each node supports, computed from what binds it rather than from anyone''s opinion. The ladder: unmapped (nothing states what the output must be), human_only (what binds it is judgement), assist (testable, but contested, gated, unowned, stale or fed by unstructured input), autonomous. reasons names every downgrade, so the grade is arguable rather than oracular — and every reason is a piece of work that would raise it.';

--
-- Name: v_autonomy; Type: VIEW; Schema: ei; Owner: -
--

CREATE VIEW ei.v_autonomy AS
 SELECT a.node_id,
    a.org_id,
    a.node_name,
    a.owner,
    a.binding_expectations,
    a.outputs,
    a.outputs_not_testable,
    a.outputs_with_criterion,
    a.outputs_without_criterion,
    a.fit_judgement,
    a.contested_binding,
    a.stale_binding,
    a.unstructured_inputs,
    a.gates_in,
    a.grade,
    a.reasons,
    a.human_call,
    (d.node_id IS NOT NULL) AS overridden,
    COALESCE((d.autonomy ->> 'grade'::text), a.grade) AS effective_grade,
    COALESCE(d.human_call, a.human_call) AS effective_human_call,
    (d.autonomy ->> 'by'::text) AS overridden_by,
    (d.autonomy ->> 'why'::text) AS override_reason
   FROM (ei.v_node_autonomy a
     LEFT JOIN ei.derived_draft d ON (((d.node_id = a.node_id) AND (d.computed = false))));

--
-- Name: VIEW v_autonomy; Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON VIEW ei.v_autonomy IS 'The autonomy call a system should act on: computed, unless a named person has overridden it. Read this one; read v_node_autonomy when you want the graph''s own answer regardless of what anybody decided about it.';

--
-- Name: v_citations; Type: VIEW; Schema: ei; Owner: -
--

CREATE VIEW ei.v_citations AS
 SELECT e.org_id,
    e.target_type,
    e.target_id,
    e.excerpt,
    e.source_label,
    e.source_date,
    d.id AS document_id,
    d.title AS document_title,
    d.source_class,
    (d.source_class = 'rupture'::text) AS is_our_own_writing
   FROM (ei.evidence e
     JOIN ei.document d ON (((d.org_id = e.org_id) AND (lower(d.source_ref) = lower(e.source_ref)))))
  WHERE (e.source_type = 'document'::text);

--
-- Name: VIEW v_citations; Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON VIEW ei.v_citations IS 'Which rows rest on which documents, and whether the document was the client''s or ours. is_our_own_writing is the laundering check: a client-attributed claim whose only support is a Rupture working document has quietly become evidence of itself.';

--
-- Name: v_context_gaps; Type: VIEW; Schema: ei; Owner: -
--

CREATE VIEW ei.v_context_gaps AS
 SELECT o.id AS org_id,
    s.key,
    s.ord,
    s.label,
    s.why,
    s.stage,
    s.stage_name,
    s.required,
    (EXISTS ( SELECT 1
           FROM ei.org_context c
          WHERE ((c.org_id = o.id) AND (c.key = s.key) AND (length(TRIM(BOTH FROM COALESCE(c.value, ''::text))) > 0)))) AS captured,
    ( SELECT count(*) AS count
           FROM ei.org_context c
          WHERE ((c.org_id = o.id) AND (c.key = s.key) AND (c.held_by IS NOT NULL))) AS beliefs,
    ( SELECT count(DISTINCT c.value) AS count
           FROM ei.org_context c
          WHERE ((c.org_id = o.id) AND (c.key = s.key) AND (c.held_by IS NOT NULL))) AS distinct_beliefs,
    (EXISTS ( SELECT 1
           FROM ei.org_context c
          WHERE ((c.org_id = o.id) AND (c.key = s.key) AND c.is_synthesis))) AS synthesised,
    s.section
   FROM (ei.org o
     CROSS JOIN ei.context_spec s);

--
-- Name: v_coverage; Type: VIEW; Schema: ei; Owner: -
--

CREATE VIEW ei.v_coverage AS
SELECT
    NULL::uuid AS node_id,
    NULL::uuid AS org_id,
    NULL::text AS key,
    NULL::text AS name,
    NULL::text AS confidence,
    NULL::text AS owner,
    NULL::text AS owner_department,
    NULL::text AS performed_by,
    NULL::text AS performed_by_kind,
    NULL::bigint AS expectations,
    NULL::boolean AS has_output,
    NULL::boolean AS has_process,
    NULL::boolean AS has_fit,
    NULL::boolean AS has_threshold,
    NULL::bigint AS holders,
    NULL::bigint AS holder_departments,
    NULL::bigint AS contested,
    NULL::boolean AS is_root,
    NULL::bigint AS edges_in,
    NULL::bigint AS edges_out;

--
-- Name: v_coverage_summary; Type: VIEW; Schema: ei; Owner: -
--

CREATE VIEW ei.v_coverage_summary AS
 SELECT org_id,
    count(*) AS nodes,
    sum(expectations) AS expectations,
    round(((100.0 * (sum(((((has_output)::integer + (has_process)::integer) + (has_fit)::integer) + (has_threshold)::integer)))::numeric) / (NULLIF((count(*) * 4), 0))::numeric)) AS coverage_pct,
    count(*) FILTER (WHERE (holders >= 2)) AS nodes_with_2plus_holders,
    count(*) FILTER (WHERE (owner IS NULL)) AS nodes_with_no_owner,
    sum(contested) AS contested
   FROM ei.v_coverage
  GROUP BY org_id;

--
-- Name: v_depth_by_scope; Type: VIEW; Schema: ei; Owner: -
--

CREATE VIEW ei.v_depth_by_scope AS
 SELECT COALESCE(d.name, od.name, '(unassigned)'::text) AS scope,
    c.org_id,
    count(*) AS known_nodes,
    sum(c.expectations) AS expectations,
    round(((100.0 * (sum(((((c.has_output)::integer + (c.has_process)::integer) + (c.has_fit)::integer) + (c.has_threshold)::integer)))::numeric) / (NULLIF((count(*) * 4), 0))::numeric)) AS depth_pct,
    count(*) FILTER (WHERE (c.has_output AND c.has_process AND c.has_fit AND c.has_threshold)) AS nodes_fully_specified,
    count(*) FILTER (WHERE (c.holders >= 2)) AS nodes_with_2plus_holders,
    count(*) FILTER (WHERE (c.holder_departments >= 2)) AS nodes_seen_from_2plus_departments,
    count(*) FILTER (WHERE (c.owner IS NULL)) AS nodes_with_no_owner,
    sum(c.contested) AS contested
   FROM ((((ei.v_coverage c
     JOIN ei.node n ON ((n.id = c.node_id)))
     LEFT JOIN ei.department d ON ((d.id = n.department_id)))
     LEFT JOIN ei.actor own ON ((own.id = n.owner_actor_id)))
     LEFT JOIN ei.department od ON ((od.id = own.department_id)))
  GROUP BY COALESCE(d.name, od.name, '(unassigned)'::text), c.org_id;

--
-- Name: VIEW v_depth_by_scope; Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON VIEW ei.v_depth_by_scope IS 'Coverage per area. A node''s scope is its own department where set, otherwise the department of whoever answers for it — ei.record_node takes no department, so without the fallback every swept node lands in one bucket and the readiness call is impossible.';

--
-- Name: v_discovery; Type: VIEW; Schema: ei; Owner: -
--

CREATE VIEW ei.v_discovery AS
 SELECT s.id AS session_id,
    s.org_id,
    s.conducted_at,
    s.question_count,
    a.name AS subject,
    s.calibration_result,
    ( SELECT count(*) AS count
           FROM ei.node n
          WHERE (n.discovered_in_session = s.id)) AS new_nodes,
    ( SELECT count(*) AS count
           FROM ei.expectation e
          WHERE (e.session_id = s.id)) AS new_expectations,
    ( SELECT count(*) AS count
           FROM ei.expectation e
          WHERE ((e.session_id = s.id) AND (e.archetype_id IS NULL))) AS non_archetype_expectations
   FROM (ei.session s
     LEFT JOIN ei.actor a ON ((a.id = s.subject_role)))
  ORDER BY s.conducted_at;

--
-- Name: v_documents; Type: VIEW; Schema: ei; Owner: -
--

CREATE VIEW ei.v_documents AS
 SELECT id AS document_id,
    org_id,
    title,
    source_class,
    location,
    authored_by,
    doc_date,
    source_ref,
    added_at,
    last_seen_at,
    (( SELECT count(*) AS count
           FROM ei.passage p
          WHERE (p.document_id = d.id)))::integer AS passages,
    (( SELECT count(*) AS count
           FROM ei.evidence e
          WHERE ((e.org_id = d.org_id) AND (e.source_type = 'document'::text) AND (lower(e.source_ref) = lower(d.source_ref)))))::integer AS rows_resting_on_it
   FROM ei.document d;

--
-- Name: VIEW v_documents; Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON VIEW ei.v_documents IS 'Every document the sweep has drawn on, with how much of the graph rests on it. A document carrying twenty rows is doing more work than anyone decided it should, and is worth a second read; one carrying none was read and found empty, which is also worth knowing before somebody reads it again.';

--
-- Name: v_expectation; Type: VIEW; Schema: ei; Owner: -
--

CREATE VIEW ei.v_expectation AS
 SELECT e.id,
    e.org_id,
    n.key AS node_key,
    n.name AS node_name,
    e.kind,
    e.statement,
    e.band,
    e.origin,
    e.testable,
    a.name AS held_by,
    a.actor_kind,
    d.name AS department,
    e.confidence,
    e.consensus,
    e.contested,
    ar.slug AS archetype,
    e.volunteered,
    e.valid_from,
    e.valid_to,
    e.notes
   FROM ((((ei.expectation e
     LEFT JOIN ei.node n ON ((n.id = e.node_id)))
     LEFT JOIN ei.actor a ON ((a.id = e.held_by)))
     LEFT JOIN ei.department d ON ((d.id = a.department_id)))
     LEFT JOIN ei.archetype ar ON ((ar.id = e.archetype_id)))
  WHERE (e.valid_to IS NULL);

--
-- Name: v_expectation_currency; Type: VIEW; Schema: ei; Owner: -
--

CREATE VIEW ei.v_expectation_currency AS
 SELECT e.id AS expectation_id,
    e.org_id,
    e.node_id,
    GREATEST((e.created_at)::date, COALESCE(s.conducted_at, (e.created_at)::date), COALESCE(( SELECT max(COALESCE(ev.source_date, (ev.captured_at)::date)) AS max
           FROM ei.evidence ev
          WHERE ((ev.target_type = 'expectation'::text) AND (ev.target_id = e.id))), (e.created_at)::date)) AS last_confirmed,
    (CURRENT_DATE - GREATEST((e.created_at)::date, COALESCE(s.conducted_at, (e.created_at)::date), COALESCE(( SELECT max(COALESCE(ev.source_date, (ev.captured_at)::date)) AS max
           FROM ei.evidence ev
          WHERE ((ev.target_type = 'expectation'::text) AND (ev.target_id = e.id))), (e.created_at)::date))) AS age_days,
        CASE
            WHEN ((CURRENT_DATE - GREATEST((e.created_at)::date, COALESCE(s.conducted_at, (e.created_at)::date), COALESCE(( SELECT max(COALESCE(ev.source_date, (ev.captured_at)::date)) AS max
               FROM ei.evidence ev
              WHERE ((ev.target_type = 'expectation'::text) AND (ev.target_id = e.id))), (e.created_at)::date))) <= 90) THEN 'fresh'::text
            WHEN ((CURRENT_DATE - GREATEST((e.created_at)::date, COALESCE(s.conducted_at, (e.created_at)::date), COALESCE(( SELECT max(COALESCE(ev.source_date, (ev.captured_at)::date)) AS max
               FROM ei.evidence ev
              WHERE ((ev.target_type = 'expectation'::text) AND (ev.target_id = e.id))), (e.created_at)::date))) <= 365) THEN 'ageing'::text
            ELSE 'stale'::text
        END AS freshness
   FROM (ei.expectation e
     LEFT JOIN ei.session s ON ((s.id = e.session_id)))
  WHERE (e.valid_to IS NULL);

--
-- Name: VIEW v_expectation_currency; Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON VIEW ei.v_expectation_currency IS 'When a standard was last confirmed by anything — the sweep that wrote it, the session it came from, or the most recent evidence attached to it — and how old that makes it. valid_to says a standard has been retired; this says nobody has looked at it in a year, which is the more common way a map becomes confidently wrong.';

--
-- Name: v_node_leverage; Type: VIEW; Schema: ei; Owner: -
--

CREATE VIEW ei.v_node_leverage AS
 WITH RECURSIVE downstream(root, node) AS (
         SELECT x.from_node,
            x.to_node
           FROM ei.edge x
        UNION
         SELECT d.root,
            x.to_node
           FROM (downstream d
             JOIN ei.edge x ON ((x.from_node = d.node)))
        ), subtree(root, node) AS (
         SELECT p.parent_id,
            p.child_id
           FROM ei.node_parent p
        UNION
         SELECT s.root,
            p.child_id
           FROM (subtree s
             JOIN ei.node_parent p ON ((p.parent_id = s.node)))
        )
 SELECT n.id AS node_id,
    n.org_id,
    n.key,
    n.name,
    (( SELECT count(*) AS count
           FROM downstream d
          WHERE (d.root = n.id)))::integer AS dependents,
    (( SELECT count(*) AS count
           FROM subtree s
          WHERE (s.root = n.id)))::integer AS descendants,
    (c.contested)::integer AS contested,
    (c.holders)::integer AS holders,
    (n.owner_actor_id IS NULL) AS no_owner,
    ((c.contested > 0) AND ((n.owner_actor_id IS NULL) OR (EXISTS ( SELECT 1
           FROM ei.expectation e
          WHERE ((e.node_id = n.id) AND (e.valid_to IS NULL) AND e.contested AND ((n.owner_actor_id = e.held_by) OR (n.owner_actor_id = e.contested_with))))))) AS decision_unowned,
    ((((( SELECT count(*) AS count
           FROM downstream d
          WHERE (d.root = n.id)) + ( SELECT count(*) AS count
           FROM subtree s
          WHERE (s.root = n.id))) +
        CASE
            WHEN (c.contested > 0) THEN 3
            ELSE 0
        END) +
        CASE
            WHEN ((c.contested > 0) AND ((n.owner_actor_id IS NULL) OR (EXISTS ( SELECT 1
               FROM ei.expectation e
              WHERE ((e.node_id = n.id) AND (e.valid_to IS NULL) AND e.contested AND ((n.owner_actor_id = e.held_by) OR (n.owner_actor_id = e.contested_with))))))) THEN 3
            ELSE 0
        END))::integer AS leverage
   FROM (ei.node n
     JOIN ei.v_coverage c ON ((c.node_id = n.id)));

--
-- Name: VIEW v_node_leverage; Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON VIEW ei.v_node_leverage IS 'How much rides on each node: dependency reach, subtree size, contest, and whether anybody could settle a disagreement here. decision_unowned asks who could arbitrate, not who signs off — a gate on the work is not authority over the standard.';

--
-- Name: v_gaps; Type: VIEW; Schema: ei; Owner: -
--

CREATE VIEW ei.v_gaps AS
 WITH rule AS (
         SELECT c.org_id,
            c.node_id,
            c.key,
            'root_fit_missing'::text AS rule,
            (('What ambition does "'::text || c.name) || '" ladder to, and what would make it the wrong one?'::text) AS question,
            'The root''s fit field is where ambition is stated. Without it nothing below inherits a constraint.'::text AS why
           FROM ei.v_coverage c
          WHERE (c.is_root AND (NOT c.has_fit))
        UNION ALL
         SELECT c.org_id,
            c.node_id,
            c.key,
            'no_expectations'::text,
            (('Who accepts "'::text || c.name) || '", and what would make them send it back?'::text),
            'No expectations and no holder. A node nobody can reject at is structure, not a node — or a real gap.'::text
           FROM ei.v_coverage c
          WHERE ((c.expectations = 0) AND (NOT c.is_root))
        UNION ALL
         SELECT c.org_id,
            c.node_id,
            c.key,
            'no_threshold'::text,
            (('How badly would it hurt if "'::text || c.name) || '" were done adequately rather than well?'::text),
            'No threshold captured. Without relative ranking there is no effort allocation.'::text
           FROM ei.v_coverage c
          WHERE ((c.expectations > 0) AND (NOT c.has_threshold))
        UNION ALL
         SELECT l_1.org_id,
            l_1.node_id,
            l_1.key,
            'contested_unowned'::text,
            (('Who is actually allowed to settle the disagreement at "'::text || l_1.name) || '"?'::text),
            'Two people disagree here and nobody is above the argument — either the work has no owner, or the owner is one of the people disagreeing. It gets re-argued instead of decided.'::text
           FROM ei.v_node_leverage l_1
          WHERE l_1.decision_unowned
        UNION ALL
         SELECT e.org_id,
            n.id,
            n.key,
            'not_testable'::text,
            (('What exactly must be true for "'::text || "left"(e.statement, 60)) || '…" to be met?'::text),
            'Stated but not testable, so not enforceable and not buildable against.'::text
           FROM (ei.expectation e
             JOIN ei.node n ON ((n.id = e.node_id)))
          WHERE ((e.testable IS FALSE) AND (e.valid_to IS NULL))
        UNION ALL
         SELECT c.org_id,
            c.node_id,
            c.key,
            'single_holder'::text,
            (('Who else holds a view on "'::text || c.name) || '" — and where would they disagree?'::text),
            'One holder gives a plausible map; two or more give a confident one, plus the contested pairs.'::text
           FROM ei.v_coverage c
          WHERE ((c.expectations > 0) AND (c.holders <= 1))
        UNION ALL
         SELECT c.org_id,
            c.node_id,
            c.key,
            'unstructured_input'::text,
            (('Could "'::text || a.name) || '" be supplied in a structured form instead?'::text),
            'An unstructured input caps this node''s autonomy however clean the judgement is. The fix is procurement, not AI.'::text
           FROM ((ei.v_coverage c
             JOIN ei.edge x ON ((x.to_node = c.node_id)))
             JOIN ei.asset a ON ((a.id = x.asset_id)))
          WHERE (a.format = 'unstructured'::text)
        UNION ALL
         SELECT a.org_id,
            NULL::uuid AS uuid,
            '—'::text,
            'orphan_asset'::text,
            (('Which step actually consumes "'::text || a.name) || '", and what makes one unusable?'::text),
            'The asset is recorded but flows along no edge, so nothing downstream can be scoped to it.'::text
           FROM ei.asset a
          WHERE (NOT (EXISTS ( SELECT 1
                   FROM ei.edge x
                  WHERE (x.asset_id = a.id))))
        UNION ALL
         SELECT c.org_id,
            c.node_id,
            c.key,
            'no_owner'::text,
            (('Who is accountable for "'::text || c.name) || '" — not who does it, who answers for it?'::text),
            'No owning actor. Work with no accountable owner is where standards quietly stop being enforced.'::text
           FROM ei.v_coverage c
          WHERE ((c.owner IS NULL) AND (c.expectations > 0))
        UNION ALL
         SELECT c.org_id,
            c.node_id,
            c.key,
            'single_department'::text,
            (('Does anyone outside that team hold a view on "'::text || c.name) || '"?'::text),
            'Every expectation here comes from one department. A cross-functional node mapped from one side produces a partial standard.'::text
           FROM ei.v_coverage c
          WHERE ((c.expectations > 1) AND (c.holder_departments <= 1))
        )
 SELECT r.org_id,
    r.key,
    r.node_id,
    COALESCE(l.name, r.key) AS node_name,
    r.rule,
    r.question,
    r.why,
    COALESCE(l.dependents, 0) AS dependents,
    COALESCE(l.descendants, 0) AS descendants,
    COALESCE(l.contested, 0) AS contested,
    COALESCE(l.decision_unowned, false) AS decision_unowned,
    COALESCE(l.leverage, 0) AS leverage,
    w.actor_id AS who_would_know_id,
    w.actor_name AS who_would_know,
    w.basis AS who_would_know_basis
   FROM ((rule r
     LEFT JOIN ei.v_node_leverage l ON ((l.node_id = r.node_id)))
     LEFT JOIN LATERAL ei.who_would_know(r.node_id) w(actor_id, actor_name, basis) ON (true));

--
-- Name: VIEW v_gaps; Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON VIEW ei.v_gaps IS 'What is not known that matters, ranked by structural leverage rather than by a priority somebody guessed, and each row naming who would know. Order by leverage desc; the components are there so the order can be checked.';

--
-- Name: v_invite_scope; Type: VIEW; Schema: ei; Owner: -
--

CREATE VIEW ei.v_invite_scope AS
 SELECT i.token,
    i.org_id,
    (count(g.*))::integer AS gaps,
    (count(*) FILTER (WHERE (open_now.hit IS NOT NULL)))::integer AS still_open,
    array_agg(g.question ORDER BY g.node_key, g.rule) FILTER (WHERE (g.question IS NOT NULL)) AS questions,
    array_agg(DISTINCT g.node_key) AS nodes
   FROM ((ei.invite i
     LEFT JOIN ei.invite_gap g ON ((g.token = i.token)))
     LEFT JOIN LATERAL ( SELECT 1 AS hit
           FROM ei.v_gaps v
          WHERE ((v.org_id = i.org_id) AND (v.key = g.node_key) AND (v.rule = g.rule))
         LIMIT 1) open_now ON (true))
  GROUP BY i.token, i.org_id;

--
-- Name: v_sources; Type: VIEW; Schema: ei; Owner: -
--

CREATE VIEW ei.v_sources AS
 SELECT e.id,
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
    s.conducted_at AS session_date,
    sub.name AS session_subject,
    ((e.source_type = 'note'::text) AND (e.captured_by IS NOT NULL)) AS is_hand_correction,
        CASE e.target_type
            WHEN 'node'::text THEN ( SELECT n.name
               FROM ei.node n
              WHERE (n.id = e.target_id))
            WHEN 'expectation'::text THEN ( SELECT (COALESCE((a.name || ' — '::text), ''::text) || "left"(x.statement, 90))
               FROM (ei.expectation x
                 LEFT JOIN ei.actor a ON ((a.id = x.held_by)))
              WHERE (x.id = e.target_id))
            WHEN 'asset'::text THEN ( SELECT a.name
               FROM ei.asset a
              WHERE (a.id = e.target_id))
            WHEN 'actor'::text THEN ( SELECT a.name
               FROM ei.actor a
              WHERE (a.id = e.target_id))
            WHEN 'edge'::text THEN ( SELECT ((f.name || ' → '::text) || t.name)
               FROM ((ei.edge x
                 JOIN ei.node f ON ((f.id = x.from_node)))
                 JOIN ei.node t ON ((t.id = x.to_node)))
              WHERE (x.id = e.target_id))
            WHEN 'context'::text THEN ( SELECT c.key
               FROM ei.org_context c
              WHERE (c.id = e.target_id))
            ELSE NULL::text
        END AS about,
        CASE e.target_type
            WHEN 'node'::text THEN e.target_id
            WHEN 'expectation'::text THEN ( SELECT x.node_id
               FROM ei.expectation x
              WHERE (x.id = e.target_id))
            WHEN 'edge'::text THEN ( SELECT x.to_node
               FROM ei.edge x
              WHERE (x.id = e.target_id))
            ELSE NULL::uuid
        END AS node_id
   FROM ((ei.evidence e
     LEFT JOIN ei.session s ON ((s.id = e.session_id)))
     LEFT JOIN ei.actor sub ON ((sub.id = s.subject_role)));

--
-- Name: VIEW v_sources; Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON VIEW ei.v_sources IS 'Every row''s evidence: who said it, in which session or document, and whether it is evidence at all or a hand correction. A correction shows as exactly that, which is what keeps the difference between what the client said and what we decided honest.';

--
-- Name: v_stage_readiness; Type: VIEW; Schema: ei; Owner: -
--

CREATE VIEW ei.v_stage_readiness AS
 SELECT org_id,
    stage,
    stage_name,
    count(*) FILTER (WHERE captured) AS captured,
    count(*) AS items,
    count(*) FILTER (WHERE (required AND (NOT captured))) AS required_missing,
    sum(beliefs) AS beliefs,
    count(*) FILTER (WHERE (distinct_beliefs > 1)) AS divergent_items
   FROM ei.v_context_gaps g
  GROUP BY org_id, stage, stage_name;

--
-- Name: v_threshold_context; Type: VIEW; Schema: ei; Owner: -
--

CREATE VIEW ei.v_threshold_context AS
 SELECT n.id AS node_id,
    n.org_id,
    n.name AS node_name,
    par.id AS parent_id,
    par.name AS parent_name,
    t.band,
    a.name AS held_by,
    (( SELECT count(*) AS count
           FROM ei.node_parent sp
          WHERE (sp.parent_id = par.id)))::integer AS siblings,
    (( SELECT count(*) AS count
           FROM (ei.node_parent sp
             JOIN ei.expectation se ON ((se.node_id = sp.child_id)))
          WHERE ((sp.parent_id = par.id) AND (se.kind = 'threshold'::text) AND (se.valid_to IS NULL) AND (se.band = t.band))))::integer AS siblings_same_band
   FROM ((((ei.node n
     JOIN ei.node_parent np ON ((np.child_id = n.id)))
     JOIN ei.node par ON ((par.id = np.parent_id)))
     JOIN ei.expectation t ON (((t.node_id = n.id) AND (t.kind = 'threshold'::text) AND (t.valid_to IS NULL))))
     LEFT JOIN ei.actor a ON ((a.id = t.held_by)));

--
-- Name: VIEW v_threshold_context; Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON VIEW ei.v_threshold_context IS 'A threshold read against the sibling set it allocates within. "High" on every node under one parent is not a ranking, it is a wish — siblings_same_band is what makes that visible rather than flattering.';

--
-- Name: workflow_fact; Type: TABLE; Schema: ei; Owner: -
--

CREATE TABLE ei.workflow_fact (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    org_id uuid NOT NULL,
    node_id uuid NOT NULL,
    key text NOT NULL,
    value text NOT NULL,
    captured_at timestamp with time zone DEFAULT now() NOT NULL
);

--
-- Name: autonomy; Type: VIEW; Schema: ei_client; Owner: -
--

CREATE VIEW ei_client.autonomy AS
 SELECT node_id,
    node_name,
    owner,
    effective_grade AS grade,
    effective_human_call AS human_call,
    reasons,
    overridden,
    binding_expectations,
    outputs,
    outputs_with_criterion,
    outputs_without_criterion,
    contested_binding,
    stale_binding,
    unstructured_inputs,
    gates_in
   FROM ei.v_autonomy a
  WHERE (org_id = ei.current_org());

--
-- Name: VIEW autonomy; Type: COMMENT; Schema: ei_client; Owner: -
--

COMMENT ON VIEW ei_client.autonomy IS 'How much autonomy each node supports and, when the answer is less than full, exactly why. An agent reads grade to decide whether to act and reasons to explain itself.';

--
-- Name: binding; Type: VIEW; Schema: ei_client; Owner: -
--

CREATE VIEW ei_client.binding AS
 SELECT b.node_id,
    n.name AS node_name,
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
   FROM (ei.node n
     JOIN LATERAL ei.binding(n.id) b(node_id, expectation_id, kind, statement, criterion, band, testable, confidence, contested, held_by, held_by_id, contested_with, origin_node_id, origin_node_name, inherited, distance, last_confirmed, freshness) ON (true))
  WHERE (n.org_id = ei.current_org());

--
-- Name: VIEW binding; Type: COMMENT; Schema: ei_client; Owner: -
--

COMMENT ON VIEW ei_client.binding IS 'What must be satisfied at each node, inherited fit included. The statement and, where one exists, the machine-checkable criterion — never the note we wrote about it.';

--
-- Name: dependency; Type: VIEW; Schema: ei_client; Owner: -
--

CREATE VIEW ei_client.dependency AS
 SELECT x.id AS edge_id,
    x.from_node,
    src.name AS from_name,
    x.to_node,
    dst.name AS to_name,
    x.edge_type,
    a.name AS asset,
    a.format AS asset_format,
    x.confidence
   FROM (((ei.edge x
     JOIN ei.node src ON ((src.id = x.from_node)))
     JOIN ei.node dst ON ((dst.id = x.to_node)))
     LEFT JOIN ei.asset a ON ((a.id = x.asset_id)))
  WHERE (x.org_id = ei.current_org());

--
-- Name: interrupt; Type: VIEW; Schema: ei_client; Owner: -
--

CREATE VIEW ei_client.interrupt AS
 SELECT n.id AS node_id,
    n.name AS node_name,
    r.reason,
    t.actor_name,
    t.basis
   FROM ((ei.node n
     CROSS JOIN ( VALUES ('acceptance'::text), ('contested'::text), ('gate'::text)) r(reason))
     JOIN LATERAL ei.interrupt_target(n.id, r.reason) t(actor_id, actor_name, basis) ON (true))
  WHERE (n.org_id = ei.current_org());

--
-- Name: VIEW interrupt; Type: COMMENT; Schema: ei_client; Owner: -
--

COMMENT ON VIEW ei_client.interrupt IS 'Who to stop and ask at each node, by the kind of decision. A null actor with a basis is an answer too: it means nobody in the graph is above the argument.';

--
-- Name: node; Type: VIEW; Schema: ei_client; Owner: -
--

CREATE VIEW ei_client.node AS
 SELECT n.id AS node_id,
    n.key,
    n.name,
    n.purpose,
    own.name AS owner,
    perf.name AS performed_by,
    d.name AS department,
    par.id AS parent_id,
    par.name AS parent_name
   FROM (((((ei.node n
     LEFT JOIN ei.actor own ON ((own.id = n.owner_actor_id)))
     LEFT JOIN ei.actor perf ON ((perf.id = n.performed_by)))
     LEFT JOIN ei.department d ON ((d.id = n.department_id)))
     LEFT JOIN ei.node_parent np ON ((np.child_id = n.id)))
     LEFT JOIN ei.node par ON ((par.id = np.parent_id)))
  WHERE (n.org_id = ei.current_org());

--
-- Name: threshold_context; Type: VIEW; Schema: ei_client; Owner: -
--

CREATE VIEW ei_client.threshold_context AS
 SELECT node_id,
    node_name,
    parent_name,
    band,
    held_by,
    siblings,
    siblings_same_band
   FROM ei.v_threshold_context
  WHERE (org_id = ei.current_org());

--
-- Name: archetype_example archetype_example_pkey; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.archetype_example
    ADD CONSTRAINT archetype_example_pkey PRIMARY KEY (id);

--
-- Name: archetype archetype_pkey; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.archetype
    ADD CONSTRAINT archetype_pkey PRIMARY KEY (id);

--
-- Name: archetype archetype_slug_key; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.archetype
    ADD CONSTRAINT archetype_slug_key UNIQUE (slug);

--
-- Name: asset_library asset_library_pkey; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.asset_library
    ADD CONSTRAINT asset_library_pkey PRIMARY KEY (id);

--
-- Name: asset_library asset_library_slug_key; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.asset_library
    ADD CONSTRAINT asset_library_slug_key UNIQUE (slug);

--
-- Name: asset asset_pkey; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.asset
    ADD CONSTRAINT asset_pkey PRIMARY KEY (id);

--
-- Name: context_spec context_spec_pkey; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.context_spec
    ADD CONSTRAINT context_spec_pkey PRIMARY KEY (key);

--
-- Name: department department_pkey; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.department
    ADD CONSTRAINT department_pkey PRIMARY KEY (id);

--
-- Name: derived_draft derived_draft_pkey; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.derived_draft
    ADD CONSTRAINT derived_draft_pkey PRIMARY KEY (node_id);

--
-- Name: document document_pkey; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.document
    ADD CONSTRAINT document_pkey PRIMARY KEY (id);

--
-- Name: edge edge_pkey; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.edge
    ADD CONSTRAINT edge_pkey PRIMARY KEY (id);

--
-- Name: evidence evidence_pkey; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.evidence
    ADD CONSTRAINT evidence_pkey PRIMARY KEY (id);

--
-- Name: expectation expectation_pkey; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.expectation
    ADD CONSTRAINT expectation_pkey PRIMARY KEY (id);

--
-- Name: framework framework_pkey; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.framework
    ADD CONSTRAINT framework_pkey PRIMARY KEY (id);

--
-- Name: house_domain house_domain_pkey; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.house_domain
    ADD CONSTRAINT house_domain_pkey PRIMARY KEY (domain);

--
-- Name: invite_gap invite_gap_pkey; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.invite_gap
    ADD CONSTRAINT invite_gap_pkey PRIMARY KEY (token, node_key, rule);

--
-- Name: invite invite_pkey; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.invite
    ADD CONSTRAINT invite_pkey PRIMARY KEY (token);

--
-- Name: node_framework node_framework_pkey; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.node_framework
    ADD CONSTRAINT node_framework_pkey PRIMARY KEY (node_id, framework_id);

--
-- Name: node node_org_id_key_key; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.node
    ADD CONSTRAINT node_org_id_key_key UNIQUE (org_id, key);

--
-- Name: node_parent node_parent_pkey; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.node_parent
    ADD CONSTRAINT node_parent_pkey PRIMARY KEY (child_id, parent_id);

--
-- Name: node node_pkey; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.node
    ADD CONSTRAINT node_pkey PRIMARY KEY (id);

--
-- Name: org_context org_context_pkey; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.org_context
    ADD CONSTRAINT org_context_pkey PRIMARY KEY (id);

--
-- Name: org_domain org_domain_pkey; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.org_domain
    ADD CONSTRAINT org_domain_pkey PRIMARY KEY (domain);

--
-- Name: org org_pkey; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.org
    ADD CONSTRAINT org_pkey PRIMARY KEY (id);

--
-- Name: passage passage_pkey; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.passage
    ADD CONSTRAINT passage_pkey PRIMARY KEY (id);

--
-- Name: actor role_pkey; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.actor
    ADD CONSTRAINT role_pkey PRIMARY KEY (id);

--
-- Name: session_message session_message_pkey; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.session_message
    ADD CONSTRAINT session_message_pkey PRIMARY KEY (id);

--
-- Name: session session_pkey; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.session
    ADD CONSTRAINT session_pkey PRIMARY KEY (id);

--
-- Name: workflow_fact workflow_fact_node_id_key_key; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.workflow_fact
    ADD CONSTRAINT workflow_fact_node_id_key_key UNIQUE (node_id, key);

--
-- Name: workflow_fact workflow_fact_pkey; Type: CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.workflow_fact
    ADD CONSTRAINT workflow_fact_pkey PRIMARY KEY (id);

--
-- Name: actor_org_email_uq; Type: INDEX; Schema: ei; Owner: -
--

CREATE UNIQUE INDEX actor_org_email_uq ON ei.actor USING btree (org_id, lower(email)) WHERE (email IS NOT NULL);

--
-- Name: archetype_example_archetype_id_idx; Type: INDEX; Schema: ei; Owner: -
--

CREATE INDEX archetype_example_archetype_id_idx ON ei.archetype_example USING btree (archetype_id);

--
-- Name: document_one_per_ref; Type: INDEX; Schema: ei; Owner: -
--

CREATE UNIQUE INDEX document_one_per_ref ON ei.document USING btree (org_id, lower(source_ref));

--
-- Name: document_org_class_idx; Type: INDEX; Schema: ei; Owner: -
--

CREATE INDEX document_org_class_idx ON ei.document USING btree (org_id, source_class);

--
-- Name: edge_from_node_idx; Type: INDEX; Schema: ei; Owner: -
--

CREATE INDEX edge_from_node_idx ON ei.edge USING btree (from_node);

--
-- Name: edge_to_node_idx; Type: INDEX; Schema: ei; Owner: -
--

CREATE INDEX edge_to_node_idx ON ei.edge USING btree (to_node);

--
-- Name: evidence_one_per_source; Type: INDEX; Schema: ei; Owner: -
--

CREATE UNIQUE INDEX evidence_one_per_source ON ei.evidence USING btree (target_type, target_id, COALESCE(session_id, '00000000-0000-0000-0000-000000000000'::uuid), COALESCE(source_type, ''::text), COALESCE(source_ref, ''::text), md5(COALESCE(excerpt, ''::text)));

--
-- Name: INDEX evidence_one_per_source; Type: COMMENT; Schema: ei; Owner: -
--

COMMENT ON INDEX ei.evidence_one_per_source IS 'One evidence row per distinct account of a thing. Re-asserting the same fact from
   the same source in the same session is not a second piece of evidence.';

--
-- Name: evidence_target_type_target_id_idx; Type: INDEX; Schema: ei; Owner: -
--

CREATE INDEX evidence_target_type_target_id_idx ON ei.evidence USING btree (target_type, target_id);

--
-- Name: expectation_node_id_idx; Type: INDEX; Schema: ei; Owner: -
--

CREATE INDEX expectation_node_id_idx ON ei.expectation USING btree (node_id);

--
-- Name: expectation_org_id_kind_idx; Type: INDEX; Schema: ei; Owner: -
--

CREATE INDEX expectation_org_id_kind_idx ON ei.expectation USING btree (org_id, kind);

--
-- Name: invite_gap_node_idx; Type: INDEX; Schema: ei; Owner: -
--

CREATE INDEX invite_gap_node_idx ON ei.invite_gap USING btree (node_id);

--
-- Name: invite_org_id_idx; Type: INDEX; Schema: ei; Owner: -
--

CREATE INDEX invite_org_id_idx ON ei.invite USING btree (org_id);

--
-- Name: node_parent_parent_id_idx; Type: INDEX; Schema: ei; Owner: -
--

CREATE INDEX node_parent_parent_id_idx ON ei.node_parent USING btree (parent_id);

--
-- Name: org_context_one_per_holder; Type: INDEX; Schema: ei; Owner: -
--

CREATE UNIQUE INDEX org_context_one_per_holder ON ei.org_context USING btree (org_id, key, COALESCE(held_by, '00000000-0000-0000-0000-000000000000'::uuid));

--
-- Name: org_domain_org_idx; Type: INDEX; Schema: ei; Owner: -
--

CREATE INDEX org_domain_org_idx ON ei.org_domain USING btree (org_id);

--
-- Name: org_recording_tag_uq; Type: INDEX; Schema: ei; Owner: -
--

CREATE UNIQUE INDEX org_recording_tag_uq ON ei.org USING btree (lower(recording_tag)) WHERE (recording_tag IS NOT NULL);

--
-- Name: passage_one_per_excerpt; Type: INDEX; Schema: ei; Owner: -
--

CREATE UNIQUE INDEX passage_one_per_excerpt ON ei.passage USING btree (document_id, md5(excerpt));

--
-- Name: passage_tsv_idx; Type: INDEX; Schema: ei; Owner: -
--

CREATE INDEX passage_tsv_idx ON ei.passage USING gin (tsv);

--
-- Name: session_message_session_id_created_at_idx; Type: INDEX; Schema: ei; Owner: -
--

CREATE INDEX session_message_session_id_created_at_idx ON ei.session_message USING btree (session_id, created_at);

--
-- Name: v_coverage _RETURN; Type: RULE; Schema: ei; Owner: -
--

CREATE OR REPLACE VIEW ei.v_coverage AS
 SELECT n.id AS node_id,
    n.org_id,
    n.key,
    n.name,
    n.confidence,
    own.name AS owner,
    ownd.name AS owner_department,
    perf.name AS performed_by,
    perf.actor_kind AS performed_by_kind,
    count(e.id) AS expectations,
    COALESCE(bool_or((e.kind = 'output'::text)), false) AS has_output,
    COALESCE(bool_or((e.kind = 'process'::text)), false) AS has_process,
    COALESCE(bool_or((e.kind = 'fit'::text)), false) AS has_fit,
    COALESCE(bool_or((e.kind = 'threshold'::text)), false) AS has_threshold,
    count(DISTINCT e.held_by) AS holders,
    count(DISTINCT ah.department_id) AS holder_departments,
    count(*) FILTER (WHERE e.contested) AS contested,
    (( SELECT count(*) AS count
           FROM ei.node_parent p
          WHERE (p.child_id = n.id)) = 0) AS is_root,
    ( SELECT count(*) AS count
           FROM ei.edge x
          WHERE (x.to_node = n.id)) AS edges_in,
    ( SELECT count(*) AS count
           FROM ei.edge x
          WHERE (x.from_node = n.id)) AS edges_out
   FROM (((((ei.node n
     LEFT JOIN ei.expectation e ON (((e.node_id = n.id) AND (e.valid_to IS NULL))))
     LEFT JOIN ei.actor ah ON ((ah.id = e.held_by)))
     LEFT JOIN ei.actor own ON ((own.id = n.owner_actor_id)))
     LEFT JOIN ei.department ownd ON ((ownd.id = own.department_id)))
     LEFT JOIN ei.actor perf ON ((perf.id = n.performed_by)))
  GROUP BY n.id, own.name, ownd.name, perf.name, perf.actor_kind;

--
-- Name: expectation expectation_human_holder; Type: TRIGGER; Schema: ei; Owner: -
--

CREATE TRIGGER expectation_human_holder BEFORE INSERT OR UPDATE ON ei.expectation FOR EACH ROW EXECUTE FUNCTION ei.enforce_human_holder();

--
-- Name: expectation recompute_consensus; Type: TRIGGER; Schema: ei; Owner: -
--

CREATE TRIGGER recompute_consensus AFTER INSERT OR DELETE OR UPDATE OF held_by, valid_to, node_id ON ei.expectation FOR EACH ROW EXECUTE FUNCTION ei.tg_recompute_consensus();

--
-- Name: actor actor_department_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.actor
    ADD CONSTRAINT actor_department_id_fkey FOREIGN KEY (department_id) REFERENCES ei.department(id) ON DELETE SET NULL;

--
-- Name: actor actor_reports_to_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.actor
    ADD CONSTRAINT actor_reports_to_fkey FOREIGN KEY (reports_to) REFERENCES ei.actor(id) ON DELETE SET NULL;

--
-- Name: archetype_example archetype_example_archetype_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.archetype_example
    ADD CONSTRAINT archetype_example_archetype_id_fkey FOREIGN KEY (archetype_id) REFERENCES ei.archetype(id) ON DELETE CASCADE;

--
-- Name: archetype_example archetype_example_expectation_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.archetype_example
    ADD CONSTRAINT archetype_example_expectation_id_fkey FOREIGN KEY (expectation_id) REFERENCES ei.expectation(id) ON DELETE SET NULL;

--
-- Name: archetype_example archetype_example_node_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.archetype_example
    ADD CONSTRAINT archetype_example_node_id_fkey FOREIGN KEY (node_id) REFERENCES ei.node(id) ON DELETE SET NULL;

--
-- Name: archetype_example archetype_example_org_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.archetype_example
    ADD CONSTRAINT archetype_example_org_id_fkey FOREIGN KEY (org_id) REFERENCES ei.org(id) ON DELETE CASCADE;

--
-- Name: asset asset_library_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.asset
    ADD CONSTRAINT asset_library_id_fkey FOREIGN KEY (library_id) REFERENCES ei.asset_library(id);

--
-- Name: asset asset_org_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.asset
    ADD CONSTRAINT asset_org_id_fkey FOREIGN KEY (org_id) REFERENCES ei.org(id) ON DELETE CASCADE;

--
-- Name: department department_led_by_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.department
    ADD CONSTRAINT department_led_by_fkey FOREIGN KEY (led_by) REFERENCES ei.actor(id) ON DELETE SET NULL;

--
-- Name: department department_org_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.department
    ADD CONSTRAINT department_org_id_fkey FOREIGN KEY (org_id) REFERENCES ei.org(id) ON DELETE CASCADE;

--
-- Name: department department_parent_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.department
    ADD CONSTRAINT department_parent_id_fkey FOREIGN KEY (parent_id) REFERENCES ei.department(id) ON DELETE SET NULL;

--
-- Name: derived_draft derived_draft_node_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.derived_draft
    ADD CONSTRAINT derived_draft_node_id_fkey FOREIGN KEY (node_id) REFERENCES ei.node(id) ON DELETE CASCADE;

--
-- Name: document document_org_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.document
    ADD CONSTRAINT document_org_id_fkey FOREIGN KEY (org_id) REFERENCES ei.org(id) ON DELETE CASCADE;

--
-- Name: edge edge_asset_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.edge
    ADD CONSTRAINT edge_asset_id_fkey FOREIGN KEY (asset_id) REFERENCES ei.asset(id);

--
-- Name: edge edge_from_node_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.edge
    ADD CONSTRAINT edge_from_node_fkey FOREIGN KEY (from_node) REFERENCES ei.node(id) ON DELETE CASCADE;

--
-- Name: edge edge_org_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.edge
    ADD CONSTRAINT edge_org_id_fkey FOREIGN KEY (org_id) REFERENCES ei.org(id) ON DELETE CASCADE;

--
-- Name: edge edge_to_node_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.edge
    ADD CONSTRAINT edge_to_node_fkey FOREIGN KEY (to_node) REFERENCES ei.node(id) ON DELETE CASCADE;

--
-- Name: evidence evidence_org_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.evidence
    ADD CONSTRAINT evidence_org_id_fkey FOREIGN KEY (org_id) REFERENCES ei.org(id) ON DELETE CASCADE;

--
-- Name: evidence evidence_session_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.evidence
    ADD CONSTRAINT evidence_session_id_fkey FOREIGN KEY (session_id) REFERENCES ei.session(id);

--
-- Name: expectation expectation_archetype_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.expectation
    ADD CONSTRAINT expectation_archetype_id_fkey FOREIGN KEY (archetype_id) REFERENCES ei.archetype(id);

--
-- Name: expectation expectation_asset_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.expectation
    ADD CONSTRAINT expectation_asset_id_fkey FOREIGN KEY (asset_id) REFERENCES ei.asset(id) ON DELETE CASCADE;

--
-- Name: expectation expectation_contested_with_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.expectation
    ADD CONSTRAINT expectation_contested_with_fkey FOREIGN KEY (contested_with) REFERENCES ei.actor(id);

--
-- Name: expectation expectation_framework_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.expectation
    ADD CONSTRAINT expectation_framework_id_fkey FOREIGN KEY (framework_id) REFERENCES ei.framework(id) ON DELETE CASCADE;

--
-- Name: expectation expectation_held_by_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.expectation
    ADD CONSTRAINT expectation_held_by_fkey FOREIGN KEY (held_by) REFERENCES ei.actor(id);

--
-- Name: expectation expectation_node_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.expectation
    ADD CONSTRAINT expectation_node_id_fkey FOREIGN KEY (node_id) REFERENCES ei.node(id) ON DELETE CASCADE;

--
-- Name: expectation expectation_org_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.expectation
    ADD CONSTRAINT expectation_org_id_fkey FOREIGN KEY (org_id) REFERENCES ei.org(id) ON DELETE CASCADE;

--
-- Name: expectation expectation_session_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.expectation
    ADD CONSTRAINT expectation_session_id_fkey FOREIGN KEY (session_id) REFERENCES ei.session(id);

--
-- Name: framework framework_org_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.framework
    ADD CONSTRAINT framework_org_id_fkey FOREIGN KEY (org_id) REFERENCES ei.org(id) ON DELETE CASCADE;

--
-- Name: invite invite_actor_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.invite
    ADD CONSTRAINT invite_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES ei.actor(id) ON DELETE SET NULL;

--
-- Name: invite invite_department_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.invite
    ADD CONSTRAINT invite_department_id_fkey FOREIGN KEY (department_id) REFERENCES ei.department(id) ON DELETE SET NULL;

--
-- Name: invite_gap invite_gap_node_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.invite_gap
    ADD CONSTRAINT invite_gap_node_id_fkey FOREIGN KEY (node_id) REFERENCES ei.node(id) ON DELETE SET NULL;

--
-- Name: invite_gap invite_gap_token_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.invite_gap
    ADD CONSTRAINT invite_gap_token_fkey FOREIGN KEY (token) REFERENCES ei.invite(token) ON DELETE CASCADE;

--
-- Name: invite invite_org_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.invite
    ADD CONSTRAINT invite_org_id_fkey FOREIGN KEY (org_id) REFERENCES ei.org(id) ON DELETE CASCADE;

--
-- Name: invite invite_session_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.invite
    ADD CONSTRAINT invite_session_id_fkey FOREIGN KEY (session_id) REFERENCES ei.session(id) ON DELETE SET NULL;

--
-- Name: node node_department_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.node
    ADD CONSTRAINT node_department_id_fkey FOREIGN KEY (department_id) REFERENCES ei.department(id) ON DELETE SET NULL;

--
-- Name: node node_discovered_in_session_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.node
    ADD CONSTRAINT node_discovered_in_session_fkey FOREIGN KEY (discovered_in_session) REFERENCES ei.session(id) ON DELETE SET NULL;

--
-- Name: node_framework node_framework_framework_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.node_framework
    ADD CONSTRAINT node_framework_framework_id_fkey FOREIGN KEY (framework_id) REFERENCES ei.framework(id) ON DELETE CASCADE;

--
-- Name: node_framework node_framework_node_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.node_framework
    ADD CONSTRAINT node_framework_node_id_fkey FOREIGN KEY (node_id) REFERENCES ei.node(id) ON DELETE CASCADE;

--
-- Name: node node_org_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.node
    ADD CONSTRAINT node_org_id_fkey FOREIGN KEY (org_id) REFERENCES ei.org(id) ON DELETE CASCADE;

--
-- Name: node node_owner_actor_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.node
    ADD CONSTRAINT node_owner_actor_id_fkey FOREIGN KEY (owner_actor_id) REFERENCES ei.actor(id) ON DELETE SET NULL;

--
-- Name: node_parent node_parent_child_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.node_parent
    ADD CONSTRAINT node_parent_child_id_fkey FOREIGN KEY (child_id) REFERENCES ei.node(id) ON DELETE CASCADE;

--
-- Name: node_parent node_parent_parent_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.node_parent
    ADD CONSTRAINT node_parent_parent_id_fkey FOREIGN KEY (parent_id) REFERENCES ei.node(id) ON DELETE CASCADE;

--
-- Name: node node_performed_by_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.node
    ADD CONSTRAINT node_performed_by_fkey FOREIGN KEY (performed_by) REFERENCES ei.actor(id);

--
-- Name: org_context org_context_held_by_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.org_context
    ADD CONSTRAINT org_context_held_by_fkey FOREIGN KEY (held_by) REFERENCES ei.actor(id) ON DELETE SET NULL;

--
-- Name: org_context org_context_org_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.org_context
    ADD CONSTRAINT org_context_org_id_fkey FOREIGN KEY (org_id) REFERENCES ei.org(id) ON DELETE CASCADE;

--
-- Name: org_context org_context_session_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.org_context
    ADD CONSTRAINT org_context_session_id_fkey FOREIGN KEY (session_id) REFERENCES ei.session(id) ON DELETE SET NULL;

--
-- Name: org_domain org_domain_org_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.org_domain
    ADD CONSTRAINT org_domain_org_id_fkey FOREIGN KEY (org_id) REFERENCES ei.org(id) ON DELETE CASCADE;

--
-- Name: passage passage_document_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.passage
    ADD CONSTRAINT passage_document_id_fkey FOREIGN KEY (document_id) REFERENCES ei.document(id) ON DELETE CASCADE;

--
-- Name: passage passage_org_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.passage
    ADD CONSTRAINT passage_org_id_fkey FOREIGN KEY (org_id) REFERENCES ei.org(id) ON DELETE CASCADE;

--
-- Name: actor role_org_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.actor
    ADD CONSTRAINT role_org_id_fkey FOREIGN KEY (org_id) REFERENCES ei.org(id) ON DELETE CASCADE;

--
-- Name: session session_department_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.session
    ADD CONSTRAINT session_department_id_fkey FOREIGN KEY (department_id) REFERENCES ei.department(id) ON DELETE SET NULL;

--
-- Name: session_message session_message_session_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.session_message
    ADD CONSTRAINT session_message_session_id_fkey FOREIGN KEY (session_id) REFERENCES ei.session(id) ON DELETE CASCADE;

--
-- Name: session session_org_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.session
    ADD CONSTRAINT session_org_id_fkey FOREIGN KEY (org_id) REFERENCES ei.org(id) ON DELETE CASCADE;

--
-- Name: session session_subject_role_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.session
    ADD CONSTRAINT session_subject_role_fkey FOREIGN KEY (subject_role) REFERENCES ei.actor(id);

--
-- Name: workflow_fact workflow_fact_node_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.workflow_fact
    ADD CONSTRAINT workflow_fact_node_id_fkey FOREIGN KEY (node_id) REFERENCES ei.node(id) ON DELETE CASCADE;

--
-- Name: workflow_fact workflow_fact_org_id_fkey; Type: FK CONSTRAINT; Schema: ei; Owner: -
--

ALTER TABLE ONLY ei.workflow_fact
    ADD CONSTRAINT workflow_fact_org_id_fkey FOREIGN KEY (org_id) REFERENCES ei.org(id) ON DELETE CASCADE;

--
-- Name: document; Type: ROW SECURITY; Schema: ei; Owner: -
--

ALTER TABLE ei.document ENABLE ROW LEVEL SECURITY;

--
-- Name: invite_gap; Type: ROW SECURITY; Schema: ei; Owner: -
--

ALTER TABLE ei.invite_gap ENABLE ROW LEVEL SECURITY;

--
-- Name: passage; Type: ROW SECURITY; Schema: ei; Owner: -
--

ALTER TABLE ei.passage ENABLE ROW LEVEL SECURITY;

--
-- Name: SCHEMA ei_client; Type: ACL; Schema: -; Owner: -
--

GRANT USAGE ON SCHEMA ei_client TO ei_client_reader;

--
-- Name: TABLE autonomy; Type: ACL; Schema: ei_client; Owner: -
--

GRANT SELECT ON TABLE ei_client.autonomy TO ei_client_reader;

--
-- Name: TABLE binding; Type: ACL; Schema: ei_client; Owner: -
--

GRANT SELECT ON TABLE ei_client.binding TO ei_client_reader;

--
-- Name: TABLE dependency; Type: ACL; Schema: ei_client; Owner: -
--

GRANT SELECT ON TABLE ei_client.dependency TO ei_client_reader;

--
-- Name: TABLE interrupt; Type: ACL; Schema: ei_client; Owner: -
--

GRANT SELECT ON TABLE ei_client.interrupt TO ei_client_reader;

--
-- Name: TABLE node; Type: ACL; Schema: ei_client; Owner: -
--

GRANT SELECT ON TABLE ei_client.node TO ei_client_reader;

--
-- Name: TABLE threshold_context; Type: ACL; Schema: ei_client; Owner: -
--

GRANT SELECT ON TABLE ei_client.threshold_context TO ei_client_reader;

--
-- Name: DEFAULT PRIVILEGES FOR TABLES; Type: DEFAULT ACL; Schema: ei_client; Owner: -
--

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA ei_client GRANT SELECT ON TABLES TO ei_client_reader;

--
-- PostgreSQL database dump complete
--

\unrestrict VZ8U6k6qdiFGfIgXaHe7SH3VhpKQUoVH16V0tbzdkD2ysTf5xluTNb31AATf09G


-- ── seed rows ────────────────────────────────────────────────────────────────

--
-- PostgreSQL database dump
--

\restrict U2iIoOhgDlnr6ZC7Gvxqjv14nfy5iVYc8KUgdPDc6fJNnY3mNyH6fZKIWhwPB7D

-- Dumped from database version 16.13 (Ubuntu 16.13-0ubuntu0.24.04.1)
-- Dumped by pg_dump version 16.13 (Ubuntu 16.13-0ubuntu0.24.04.1)

--
-- Data for Name: archetype; Type: TABLE DATA; Schema: ei; Owner: -
--

COPY ei.archetype (id, slug, kind, pattern_statement, sector, notes, created_at) FROM stdin;
3ed3a167-37f3-49b8-bd87-d3121cb9b503	compliance-versus-expansion	process	The brief must be pushed, not obeyed. Compliance is the safe failure.	\N	\N	2026-08-23 08:16:35.852226+00
62c4e523-3639-44df-a530-42a8da267f87	depletion-not-capability	threshold	The team knows the better move and skips it under load.	\N	A failure class AI removes structurally, because it does not economise.	2026-08-23 08:16:35.853154+00
1eb3f475-63b1-4927-978f-796b489f5434	irreversible-core-recoverable-surface	threshold	Threshold is higher on the parts that cannot be fixed later.	\N	Threshold rises where an error cannot be corrected downstream.	2026-08-23 08:16:35.853627+00
03feba4e-99d1-4f75-97f1-e8da65a30c5c	receiver-extrapolation-capacity	fit	Whether the receiver can imagine execution from thinking alone determines how much must be shown rather than argued.	\N	\N	2026-08-23 08:16:35.853974+00
8f2d2f19-8e1b-4ad8-8757-2ebb3488feec	survives-the-giveaway	output	A finding is strong if it holds even when handed to a competitor.	\N	Independent of who acts on it; checkable before commitment.	2026-08-23 08:16:35.854331+00
0613b6e2-d6d5-403b-96dd-c669485a9c8d	unlabelled-recognition	output	The finding is agreed once evidenced, and was not already articulated by the receiver.	\N	Candidate — needs a second sighting.	2026-08-23 08:16:35.854685+00
\.

--
-- Data for Name: asset_library; Type: TABLE DATA; Schema: ei; Owner: -
--

COPY ei.asset_library (id, slug, name, sector, notes) FROM stdin;
\.

--
-- Data for Name: context_spec; Type: TABLE DATA; Schema: ei; Owner: -
--

COPY ei.context_spec (key, ord, label, why, required, stage, stage_name, section) FROM stdin;
ambition	1	What is this company trying to become?	Recorded from stage 01. The root fit — everything captured below inherits it. It has to be sharp enough to rule something out.	t	1	The company	The company
market_position	2	Where do they play, and how are they currently seen?	Fit expectations are meaningless without knowing which market the work has to succeed in.	f	2	Define the standard	Define the standard
competitive_set	3	Who are they measured against?	Determines what "good enough" means — standards are relative to the field.	f	2	Define the standard	Define the standard
internal_frame	4	What does this business believe about itself that it has never tested?	Stage 02 as believed today. The assumptions the organisation optimises inside. Captured as belief, not verdict — the stage 02 work is what tests it.	f	2	Define the standard	Define the standard
market_frame	5	What does the market take for granted?	Stage 02 as believed today. The constraints everyone in the category treats as fixed.	f	2	Define the standard	Define the standard
basis_of_advantage	8	What do they believe actually wins them business?	Where thresholds should be highest. If nobody can answer this, that is the first finding.	f	3	Discover the market advantage	Discover the market advantage
pressure	9	What is changing that makes this urgent?	Explains which expectations are about to stop being fit for purpose.	f	3	Discover the market advantage	Discover the market advantage
domain_of_advantage	10	The domain of advantage, once chosen	Filled after stage 03 is done, not during the audit. Until then the audit records what people believe instead.	f	3	Discover the market advantage	Discover the market advantage
believed_advantage	11	Where do they think their advantage lies today?	Stage 03 as believed today. Where senior people disagree here is usually the most useful thing the audit produces.	f	3	Discover the market advantage	Discover the market advantage
external_constraints	15	Regulatory or contractual gates, and who holds them	The constraint-gate archetype. Usually held by someone never in the room.	t	4	The work	The work
key_systems	16	Where does work and knowledge actually live?	Retrieval scope resolves to real locations or it is not implementable.	t	5	Systems and AI	Systems and AI
current_ai_use	17	What AI is already deployed, and what is it expected to do?	Stage 05 as it stands today. Also flags where standards may already have drifted.	t	5	Systems and AI	Systems and AI
operating_model	6	How is the company structured to deliver?	Populates the department tree and shows which handoffs cross organisational boundaries.	t	2	Define the standard	Your area
remit	7	What part of the business are you responsible for?	The senior person's patch. Scopes everything else they say and tells us which department to attach it to.	t	2	Define the standard	Your area
ways_of_working	12	Cadence, rituals, and how work moves between people	Where handoffs actually happen, which is where expectations live.	t	3	Discover the market advantage	Your team
decision_rights	13	Who decides what, and who can overrule?	Feeds authorising edges. Contested expectations are unresolvable without this.	t	3	Discover the market advantage	Your team
team_shape	14	Who is in your team, and who reports to whom?	The ownership tree. Also the interview list for the depth phase.	t	3	Discover the market advantage	Your team
\.

--
-- Data for Name: house_domain; Type: TABLE DATA; Schema: ei; Owner: -
--

COPY ei.house_domain (domain) FROM stdin;
thisisrupture.com
\.

--
-- PostgreSQL database dump complete
--

\unrestrict U2iIoOhgDlnr6ZC7Gvxqjv14nfy5iVYc8KUgdPDc6fJNnY3mNyH6fZKIWhwPB7D

