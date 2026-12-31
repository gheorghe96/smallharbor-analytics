#!/bin/sh
# Usage: tests/run-test.sh <test.sql> <migration.sql>...
# Runs the migrations (the ones not yet applied) and the scenarios inside one transaction on the linked project, then
# rolls everything back. Prints a row per check; the last line says how many failed.
set -e
cd "$(dirname "$0")/.."
TEST="$1"; shift
OUT="${TMPDIR:-/tmp}/sh-test.sql"
{
  echo "begin;"
  for m in "$@"; do cat "$m"; done
  cat "$TEST"
  echo "select n, t, got, want, (got is not distinct from want) as pass from res order by n;"
  echo "rollback;"
} > "$OUT"
supabase db query --linked -f "$OUT" | python3 -c '
import sys, json
t = sys.stdin.read()
try:
    d = json.loads(t[t.index("{"):]); rows = d["rows"]
except Exception:
    import re
    m = re.search(r"ERROR:[^\"]*", t)
    print((m.group(0) if m else t[:2000]).replace("\\n", "\n")[:1500]); sys.exit(1)
def same(r):
    if r["pass"]: return True
    try:
        a, b = r["got"].split("/"), r["want"].split("/")
        return len(a) == len(b) and all(abs(float(x) - float(y)) < 1e-6 for x, y in zip(a, b))
    except Exception:
        return False
bad = [r for r in rows if not same(r)]
for r in bad: print("FAIL", r["t"], "got=" + str(r["got"]), "want=" + str(r["want"]))
print(len(rows), "checks,", len(bad), "failed")
sys.exit(1 if bad else 0)'
