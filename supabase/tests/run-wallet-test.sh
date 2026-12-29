#!/bin/sh
# Applies migration 0017 + the wallet scenarios inside a transaction on the linked project, then rolls everything back.
# Needs `supabase link`. Nothing is kept.
set -e
cd "$(dirname "$0")/.."
OUT="${TMPDIR:-/tmp}/wallet-test.sql"
{ echo "begin;"; cat migrations/0017_wallet.sql; cat tests/wallet_scenarios.sql | grep -v '^select n, t, got'; echo "select n, t, got, want, (got = want) as pass from res order by n;"; echo "rollback;"; } > "$OUT"
supabase db query --linked -f "$OUT"
