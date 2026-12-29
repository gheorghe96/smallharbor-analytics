#!/bin/sh
# Applies migration 0018 (0017 is already on the project) and the wallet scenarios inside a transaction on the linked project, then rolls everything back.
# Needs `supabase link`. Nothing is kept. Prints one row per check.
set -e
cd "$(dirname "$0")/.."
OUT="${TMPDIR:-/tmp}/wallet-test.sql"
{
  echo "begin;"
  cat migrations/0018_wallet_dashboard.sql
  grep -v '^select n, t, got' tests/wallet_scenarios.sql
  cat tests/wallet_dashboard_scenarios.sql
  echo "select n, t, got, want, (got = want) as pass from (select n, t, got, want from res union all select 1000 + n, t, got, want from res2) x order by n;"
  echo "rollback;"
} > "$OUT"
supabase db query --linked -f "$OUT"
