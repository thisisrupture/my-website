-- F2 — descriptive text must not become a person or a department.
--
-- ei.actor_id find-or-creates on any string, so the agent's prose became actor rows:
-- "No clear owner", "Subject (acknowledges this as personal failure)", "Dan Whitcombe
-- and BDM". The worst of those is "No clear owner" — an unowned node is a FINDING, and
-- recording it as a person who owns it means v_gaps.no_owner can never fire.
--
-- The guard goes at the resolver, not in the prompt, because an available tool
-- eventually gets used with whatever string the model has to hand.

create or replace function ei.clean_name(p text)
returns text language sql immutable as $$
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
$$;

comment on function ei.clean_name(text) is
  'Returns the name if the string is plausibly one, otherwise null. Used by every
   optional actor reference so that descriptive text never becomes a person.';


-- The subject of the interview, referred to obliquely. The agent writes "Subject"
-- constantly because that is how the transcript reads to it; it means the person
-- sitting in front of it, who already has a row.
create or replace function ei.actor_ref(p_org uuid, p_name text, p_session uuid default null)
returns uuid language plpgsql as $$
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
end $$;

comment on function ei.actor_ref(uuid, text, uuid) is
  'Optional actor reference: null when the string is not a name, the session subject
   when it is "Subject" or similar, otherwise find-or-create.';


-- ── the record_* functions now route optional references through actor_ref ─────

create or replace function ei.record_node(p_org uuid, p_session uuid, p_name text,
  p_purpose text default null, p_performed_by text default null, p_owner text default null,
  p_parent text default null, p_notes text default null, p_src jsonb default null)
returns text language plpgsql as $$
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


create or replace function ei.record_expectation(p_org uuid, p_session uuid, p_node text,
  p_kind text, p_statement text, p_held_by text, p_confidence text,
  p_volunteered boolean default null, p_band text default null,
  p_testable boolean default null, p_archetype text default null,
  p_contested_with text default null, p_notes text default null, p_src jsonb default null)
returns text language plpgsql as $$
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

  v_against := ei.actor_ref(p_org, p_contested_with, p_session);

  insert into ei.expectation (org_id, target_type, node_id, kind, statement, band, held_by,
                              archetype_id, origin, testable, confidence, consensus,
                              contested, contested_with, session_id, volunteered, notes)
  values (p_org, 'node', v_node, p_kind, p_statement, p_band, v_holder,
          ei.archetype_id(p_archetype), 'captured', p_testable, p_confidence, 'single',
          v_against is not null, v_against, p_session, p_volunteered, p_notes)
  returning id into v_exp;

  perform ei.attach_src(p_org, 'expectation', v_exp, p_src, p_session);

  if v_against is not null then v_flag := ' [CONTESTED]'; end if;
  if p_archetype is null then
    v_new := ' [no archetype — counts toward the session quota]';
  end if;
  return format('recorded %s expectation on %s%s%s', p_kind, p_node, v_flag, v_new);
end $$;


create or replace function ei.record_department(p_org uuid, p_session uuid,
  p_name text default null, p_remit text default null, p_objectives text default null,
  p_led_by text default null, p_parent text default null)
returns text language plpgsql as $$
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


create or replace function ei.record_team_member(p_org uuid, p_session uuid, p_name text,
  p_job_title text default null, p_department text default null,
  p_reports_to text default null, p_seniority text default null, p_email text default null)
returns text language plpgsql as $$
declare v_actor uuid; v_dept uuid; v_mgr uuid; v_ext boolean; v_clean text;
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

  v_dept := ei.dept_id(p_org, p_department, p_session);
  v_mgr  := ei.actor_ref(p_org, p_reports_to, p_session);
  if v_mgr = v_actor then v_mgr := null; end if;

  update ei.actor set job_title     = coalesce(p_job_title, job_title),
                      department_id = coalesce(v_dept, department_id),
                      reports_to    = coalesce(v_mgr, reports_to),
                      seniority     = coalesce(p_seniority, seniority)
   where id = v_actor;

  return format('recorded %s%s', v_clean,
    case when v_mgr is null then '' else ', reporting to ' ||
         (select name from ei.actor where id = v_mgr) end);
end $$;


-- Departments need one extra rule that people do not. "Halberd LLP (external)" is a
-- law firm, and it survives clean_name because "Halberd LLP" has the shape of a
-- department name. The marker the agent puts in the parenthetical is the honest
-- signal, and stripping parentheticals threw it away. Note this tests the RAW string:
-- "External Affairs" is a real department and must survive.
create or replace function ei.clean_dept_name(p text)
returns text language sql immutable as $$
  select case
    when coalesce(p,'') ~* '\([^)]*(external|third.party|outsourced|agency|supplier|vendor)[^)]*\)'
      then null
    else ei.clean_name(p) end
$$;

create or replace function ei.dept_id(p_org uuid, p_name text default null,
                                      p_session uuid default null)
returns uuid language plpgsql as $$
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
