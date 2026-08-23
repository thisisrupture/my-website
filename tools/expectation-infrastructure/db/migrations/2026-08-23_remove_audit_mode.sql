-- ei_remove_audit_mode
--
-- The seventeen-question audit script and skeleton mode go entirely.
--
-- The reasoning is in docs/app-purpose-and-shape.md: the expectation-map skill now
-- establishes structure from real evidence, so a general structural audit run by the
-- application is the wrong instrument at the wrong time. What survives is the depth
-- protocol, retargeted so that every session opens on a named gap — and a session that
-- always opens on a gap has no mode to choose between.
--
-- Dropped here rather than left inert on purpose. A mode column with one legal value is
-- a branch the next reader has to prove is dead; a readiness view nothing selects from
-- is a view somebody eventually selects from.

begin;

-- the skeleton readiness checklist and the summary over it
drop view if exists ei.v_skeleton_summary;
drop view if exists ei.v_skeleton_readiness;
drop table if exists ei.skeleton_spec;

-- every node is in the map. There is no second, smaller map to be in.
alter table ei.node drop column if exists in_skeleton;

-- one kind of session, one kind of invite
alter table ei.session drop constraint if exists session_mode_check;
alter table ei.session drop column if exists mode;

alter table ei.invite drop constraint if exists invite_mode_check;
alter table ei.invite drop column if exists mode;

commit;
