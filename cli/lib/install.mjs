import { writeFileSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
import readline from "node:readline";
import {
  BACKEND, CliError, sb, stage, query, parseJson, listMigrations, pendingMigrations, isRef, isEmail, sqlString, randomHex,
} from "./util.mjs";

const FUNCTIONS = ["ingest", "sdk", "apple-notifications", "play-notifications", "revenuecat-webhook"];
const say = (s = "") => console.log(s);

function need(ref) {
  if (!isRef(ref)) throw new CliError("Pass your project ref: --project-ref abcdefghijklmnopqrst (Supabase dashboard → Project Settings → General).");
}

/** Hidden password prompt in the user's own terminal. */
export function askPassword(label) {
  return new Promise((resolve, reject) => {
    if (!process.stdin.isTTY) return reject(new CliError("No terminal to ask for a password. Set SMALLHARBOR_ADMIN_PASSWORD instead."));
    const rl = readline.createInterface({ input: process.stdin, output: process.stdout, terminal: true });
    const write = rl._writeToOutput;
    rl._writeToOutput = (s) => { if (s.includes(label)) write.call(rl, s); };
    rl.question(label, (a) => { rl.close(); console.log(); resolve(a); });
  });
}

export function applyMigrations(dir) {
  query(dir, `create table if not exists public.analytics_migrations (name text primary key, applied_at timestamptz not null default now());
              alter table public.analytics_migrations enable row level security;`);
  const applied = query(dir, "select name from public.analytics_migrations").map((r) => r.name);
  const todo = pendingMigrations(listMigrations(), applied);
  for (const f of todo) {
    say(`  applying ${f}`);
    query(dir, "", { file: join(BACKEND, "migrations", f) });
    query(dir, `insert into public.analytics_migrations (name) values (${sqlString(f)}) on conflict do nothing`);
  }
  return { applied: applied.length, ran: todo.length };
}

export function deployFunctions(dir, ref) {
  for (const fn of FUNCTIONS) {
    say(`  deploying ${fn}`);
    const r = sb(["functions", "deploy", fn, "--project-ref", ref, "--workdir", dir, "--use-api"]);
    if (r.code !== 0) throw new CliError(`Deploying ${fn} failed:\n${(r.err || r.out).trim().split("\n").slice(-6).join("\n")}`);
  }
}

function keys(ref) {
  const r = sb(["projects", "api-keys", "--project-ref", ref, "-o", "json"]);
  if (r.code !== 0) throw new CliError("Could not read the project's API keys. Are you logged in as the project's owner (supabase login)?");
  const list = parseJson(r.out);
  const pick = (...pred) => list.find((k) => pred.every((p) => p(k)))?.api_key;
  return {
    anon: pick((k) => k.type === "publishable") ?? pick((k) => k.name === "anon"),
    service: pick((k) => k.type === "secret") ?? pick((k) => k.name === "service_role"),
  };
}

async function ensureAdmin(url, serviceKey, dir, email, password) {
  const res = await fetch(`${url}/auth/v1/admin/users`, {
    method: "POST",
    headers: { "content-type": "application/json", apikey: serviceKey, authorization: `Bearer ${serviceKey}` },
    body: JSON.stringify({ email, password, email_confirm: true }),
  });
  if (res.status === 422 || res.status === 409) say(`  ${email} already has an account; keeping its password`);
  else if (!res.ok) throw new CliError(`Could not create the admin user (HTTP ${res.status}).`);
  else say(`  created ${email}`);
  query(dir, `insert into public.analytics_admins (user_id) select id from auth.users where lower(email) = lower(${sqlString(email)}) on conflict do nothing`);
}

function ensurePushToken(ref) {
  const r = sb(["secrets", "list", "--project-ref", ref, "-o", "json"]);
  const names = r.code === 0 ? parseJson(r.out).map((s) => s.name) : [];
  if (names.includes("PLAY_PUSH_TOKEN")) return null;
  const token = randomHex(16);
  const s = sb(["secrets", "set", `PLAY_PUSH_TOKEN=${token}`, "--project-ref", ref]);
  if (s.code !== 0) throw new CliError("Could not set the PLAY_PUSH_TOKEN secret.");
  return token;
}

export async function init(opts) {
  const ref = opts["project-ref"] ?? process.env.SMALLHARBOR_PROJECT_REF;
  need(ref);
  const email = opts.email;
  if (!isEmail(email)) throw new CliError("Pass the email you will sign in with: --email you@example.com");
  const url = `https://${ref}.supabase.co`;

  say(`Installing Smallharbor into ${url}\n`);
  const st = stage(ref);
  try {
    say("Database");
    const m = applyMigrations(st.dir);
    say(m.ran ? `  ${m.ran} migration(s) applied` : "  already up to date");
    say("Functions");
    deployFunctions(st.dir, ref);
    say("Admin user");
    const k = keys(ref);
    if (!k.anon || !k.service) throw new CliError("Could not find the project's API keys.");
    const password = process.env.SMALLHARBOR_ADMIN_PASSWORD ?? (await askPassword(`Choose a password for ${email} (used only if the account is new): `));
    if (!password || password.length < 8) throw new CliError("Use a password of at least 8 characters.");
    await ensureAdmin(url, k.service, st.dir, email, password);
    say("Secrets");
    const token = ensurePushToken(ref);
    say(token ? "  PLAY_PUSH_TOKEN created (shown below, once)" : "  PLAY_PUSH_TOKEN already set");

    say("\nDone. Next:");
    say(`  1. Open the dashboard and connect:`);
    say(`     npx @smallharbor/cli dashboard      (runs on your machine, recommended)`);
    say(`     https://smallharbor.app/dashboard/#/connect?url=${encodeURIComponent(url)}&key=${encodeURIComponent(k.anon)}`);
    say(`     Project URL: ${url}`);
    say(`     Anon key:    ${k.anon}   (public by design)`);
    say(`  2. Sign in as ${email}, add your app, and copy its app key.`);
    say(`  3. In your app, set the SDK endpoint to ${url}/functions/v1/ingest`);
    if (token) say(`\n  Google Play notifications token (save it, it is not shown again): ${token}`);
    say(`\n  Tip: in Supabase → Authentication → Providers, turn off "Allow new users to sign up". Only the account above can use the dashboard anyway.`);
  } finally { st.cleanup(); }
}

export async function update(opts) {
  const ref = opts["project-ref"] ?? process.env.SMALLHARBOR_PROJECT_REF;
  need(ref);
  say(`Updating Smallharbor in https://${ref}.supabase.co\n`);
  const st = stage(ref);
  try {
    say("Database");
    const m = applyMigrations(st.dir);
    say(m.ran ? `  ${m.ran} migration(s) applied` : "  already up to date");
    say("Functions");
    deployFunctions(st.dir, ref);
    say("\nDone.");
  } finally { st.cleanup(); }
}

export async function status(opts) {
  const ref = opts["project-ref"] ?? process.env.SMALLHARBOR_PROJECT_REF;
  need(ref);
  const st = stage(ref);
  try {
    const rows = query(st.dir, "select name from public.analytics_migrations").map((r) => r.name);
    const all = listMigrations();
    const todo = pendingMigrations(all, rows);
    say(`Project:     https://${ref}.supabase.co`);
    say(`Migrations:  ${rows.length}/${all.length} applied${todo.length ? ` (pending: ${todo.join(", ")})` : ""}`);
    const admins = query(st.dir, "select count(*)::int as n from public.analytics_admins")[0]?.n ?? 0;
    say(`Admins:      ${admins}`);
    for (const fn of FUNCTIONS) {
      const res = await fetch(`https://${ref}.supabase.co/functions/v1/${fn}`, { method: "POST", headers: { "content-type": "application/json" }, body: "{}" }).catch(() => null);
      // An installed function answers (usually 400/401/405); a missing one answers 404 from the platform.
      say(`Function ${fn.padEnd(20)} ${res && res.status !== 404 ? "deployed" : "NOT FOUND"}`);
    }
    say(todo.length ? "\nRun: npx @smallharbor/cli update --project-ref " + ref : "\nUp to date.");
  } finally { st.cleanup(); }
}

export async function play(opts) {
  const ref = opts["project-ref"] ?? process.env.SMALLHARBOR_PROJECT_REF;
  need(ref);
  const file = opts["service-account"];
  if (typeof file !== "string") throw new CliError("Pass the Google service account key file: --service-account ./key.json");
  let json;
  try { json = readFileSync(file, "utf8"); JSON.parse(json); } catch { throw new CliError(`${file} is not readable JSON.`); }
  const tmp = join(tmpdir(), `.smallharbor-${randomHex(6)}.env`);
  writeFileSync(tmp, `PLAY_SERVICE_ACCOUNT_JSON=${JSON.stringify(json)}\n`, { mode: 0o600 });
  try {
    const r = sb(["secrets", "set", "--env-file", tmp, "--project-ref", ref]);
    if (r.code !== 0) throw new CliError("Setting the secret failed:\n" + (r.err || r.out).trim().split("\n").slice(-3).join("\n"));
  } finally { try { (await import("node:fs")).rmSync(tmp, { force: true }); } catch { /* already gone */ } }
  say("PLAY_SERVICE_ACCOUNT_JSON set. Invite its client_email to your Play Console (Users and permissions) with access to your app.");
}
