-- Dump the current ei.* write path as readable DDL. Run it in the Supabase SQL editor
-- and paste the result into migrations/functions.sql when you want a version-controlled
-- copy of what is actually live.
select string_agg(pg_get_functiondef(p.oid), E';\n\n' order by p.proname) as ddl
  from pg_proc p
 where p.pronamespace = 'ei'::regnamespace;
