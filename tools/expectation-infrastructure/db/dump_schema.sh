#!/usr/bin/env bash
# Regenerate db/schema.sql from a live database.
#
# Supabase's Postgres is not reachable from every environment (the Cowork container and
# the desktop VM both have egress blocked to it), so this runs against whichever
# database DATABASE_URL points at — normally the local replica, which the migrations
# are applied to first. pg_dump does the work; the catalogue queries that built the
# first version of this file are no longer needed.
set -euo pipefail

OUT="${1:-schema.sql}"
DB="${DATABASE_URL:?set DATABASE_URL to the database to dump}"

{
  cat <<'HDR'
-- ei schema — the whole contract in one file: tables, constraints, the ei.record_*
-- write path, the invariant triggers, the views and the seed rows.
--
-- Regenerate with ./dump_schema.sh after applying a migration.
--
-- Load it into a throwaway local Postgres to run the app without touching Supabase:
--     initdb -D /tmp/pg && pg_ctl -D /tmp/pg -o "-p 5432" start
--     createdb eitest && psql -d eitest -f db/schema.sql
--     DATABASE_URL="postgresql://postgres@127.0.0.1:5432/eitest" uvicorn app.main:app
HDR
  echo
  # pg_dump emits functions before the tables they read, and a SQL-language function
  # body is validated at creation time, so ei.archetype_id fails on "relation
  # ei.archetype does not exist" unless validation is deferred.
  echo "set check_function_bodies = false;"
  echo
  # The reader role is cluster-level, so pg_dump never emits it however many schemas it
  # is given — and without it the ei_client grants at the end of the dump fail on a fresh
  # database. Idempotent, and it comes first because the views are granted to it.
  cat <<'ROLE'
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'ei_client_reader') then
    create role ei_client_reader nologin;
  end if;
end $$;
ROLE
  echo
  # Both schemas: ei is the graph and the write path, ei_client is the scoped read
  # surface a client's own systems are pointed at. Dumping only ei would leave the
  # tenancy boundary out of the file that claims to be the whole contract.
  pg_dump "$DB" --schema=ei --schema=ei_client --schema-only --no-owner \
    | grep -v '^SET \|^SELECT pg_catalog.set_config' \
    | cat -s
  echo
  echo "-- ── seed rows ────────────────────────────────────────────────────────────────"
  echo
  pg_dump "$DB" --schema=ei --data-only --no-owner --no-privileges \
          --table='ei.context_spec' \
          --table='ei.archetype' --table='ei.asset_library' --table='ei.house_domain' \
    | grep -v '^SET \|^SELECT pg_catalog.set_config' | cat -s
} > "$OUT"

echo "wrote $OUT ($(wc -l < "$OUT") lines)"
