#!/bin/sh
# Applies supabase/migrations/*.sql to the linked project WITHOUT touching supabase_migrations.schema_migrations.
# Use this on a Supabase project shared with another app whose own migration history uses the same version numbers
# (0001..): `supabase db push` would think ours are already applied, and extra history rows would break the other
# app's own `db push`. Progress is tracked in public.analytics_migrations instead. Safe to re-run.
set -e
cd "$(dirname "$0")"
DIR="$(pwd)"
supabase db query --linked "create table if not exists public.analytics_migrations (name text primary key, applied_at timestamptz not null default now()); alter table public.analytics_migrations enable row level security;" >/dev/null
for f in migrations/*.sql; do
  n=$(basename "$f")
  done=$(supabase db query --linked "select count(*) as c from public.analytics_migrations where name = '$n'" | grep -o '"c": *"\{0,1\}[0-9]*' | grep -o '[0-9]*$')
  if [ "$done" = "0" ]; then
    echo "applying $n"
    supabase db query --linked -f "$DIR/$f" >/dev/null
    supabase db query --linked "insert into public.analytics_migrations (name) values ('$n')" >/dev/null
  else
    echo "skip $n (already applied)"
  fi
done
