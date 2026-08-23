-- F4 — Helen Voss, the CEO, ended up filed under Commercial.
--
-- ei.dept_id falls back to the session's department whenever none is named, so anyone
-- the subject mentions in passing is absorbed into the interviewee's team. That is the
-- right default for the subject's own reports and wrong for everyone else, and the
-- function cannot tell them apart from an omission — silence was being read as
-- evidence.
--
-- The reporting line can tell them apart. Somebody who reports into this area is in it;
-- somebody who reports elsewhere, or to nobody named, is not placed at all. A null
-- department is honest and shows up as a gap. A wrong one does not.
--
-- record_node keeps the session fallback untouched: work described in a scoped
-- interview really does belong to that scope.

create or replace function ei.record_team_member(p_org uuid, p_session uuid, p_name text,
  p_job_title text default null, p_department text default null,
  p_reports_to text default null, p_seniority text default null, p_email text default null)
returns text language plpgsql as $$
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
