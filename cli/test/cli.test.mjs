import test from "node:test";
import assert from "node:assert/strict";
import { join } from "node:path";
import { parseArgs, isRef, isEmail, sqlString, pendingMigrations, listMigrations } from "../lib/util.mjs";
import { resolvePath } from "../lib/serve.mjs";

test("parseArgs", () => {
  assert.deepEqual(parseArgs(["--project-ref", "abc", "--email=a@b.co", "--x"]), { _: [], "project-ref": "abc", email: "a@b.co", x: true });
});
test("project ref and email validation", () => {
  assert.ok(isRef("abcdefghijklmnopqrst"));
  assert.ok(!isRef("short")); assert.ok(!isRef("ABCDEFGHIJKLMNOPQRST")); assert.ok(!isRef("abcdefghijklmnopqrs'"));
  assert.ok(isEmail("me@example.com"));
  assert.ok(!isEmail("a'; drop table x;--@b.co")); assert.ok(!isEmail("no-at"));
});
test("sqlString escapes quotes", () => { assert.equal(sqlString("a'b"), "'a''b'"); });
test("pendingMigrations", () => {
  assert.deepEqual(pendingMigrations(["0001_a.sql", "0002_b.sql", "0003_c.sql"], ["0001_a.sql", "0002_b.sql"]), ["0003_c.sql"]);
});
test("migrations are ordered and contiguous", () => {
  let list; try { list = listMigrations(); } catch { return; } // only after `npm run bundle`
  list.forEach((f, i) => assert.equal(Number(f.slice(0, 4)), i + 1, `gap before ${f}`));
});
test("serve: no path traversal", () => {
  const root = "/srv/dash";
  assert.equal(resolvePath(root, "/dashboard/../../etc/passwd"), null);
  assert.equal(resolvePath(root, "/dashboard/%2e%2e/%2e%2e/etc/passwd"), null);
  assert.equal(resolvePath(root, "/dashboard/a%00b"), null);
  assert.equal(resolvePath(root, "/dashboard/assets/x.js"), join(root, "assets/x.js"));
  assert.equal(resolvePath(root, "/dashboard/"), join(root, "index.html"));
});
