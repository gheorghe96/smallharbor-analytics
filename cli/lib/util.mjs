import { spawnSync } from "node:child_process";
import { readdirSync, existsSync, mkdtempSync, cpSync, mkdirSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import { randomBytes } from "node:crypto";

export const PKG_ROOT = join(dirname(fileURLToPath(import.meta.url)), "..");
export const BACKEND = join(PKG_ROOT, "backend");
export const DASHBOARD = join(PKG_ROOT, "dashboard");

export class CliError extends Error {}

/** `--project-ref abc --email x` -> { "project-ref": "abc", email: "x" }; bare `--flag` is true. */
export function parseArgs(argv) {
  const out = { _: [] };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a.startsWith("--")) {
      const [k, v] = a.slice(2).split("=");
      if (v !== undefined) out[k] = v;
      else if (argv[i + 1] !== undefined && !argv[i + 1].startsWith("--")) out[k] = argv[++i];
      else out[k] = true;
    } else out._.push(a);
  }
  return out;
}

export const isRef = (s) => typeof s === "string" && /^[a-z0-9]{20}$/.test(s);
export const isEmail = (s) => typeof s === "string" && /^[^\s@'"\\;]+@[^\s@'"\\;]+\.[^\s@'"\\;]+$/.test(s);
export const sqlString = (s) => "'" + String(s).replace(/'/g, "''") + "'";

/** Migration files in apply order (0001_..., 0002_...). */
export function listMigrations(dir = join(BACKEND, "migrations")) {
  return readdirSync(dir).filter((f) => /^\d{4}_.+\.sql$/.test(f)).sort();
}
export const pendingMigrations = (all, applied) => all.filter((f) => !new Set(applied).has(f));

export function randomHex(bytes = 16) { return randomBytes(bytes).toString("hex"); }

// ---- the Supabase CLI ----------------------------------------------------------------------------
let bin = null;
function supabaseCmd() {
  if (bin) return bin;
  const has = spawnSync("supabase", ["--version"], { encoding: "utf8" });
  bin = has.status === 0 ? ["supabase"] : ["npx", "--yes", "supabase@latest"];
  return bin;
}

/** Runs `supabase <args>`; returns { code, out, err }. Never prints secrets: callers decide what to show. */
export function sb(args, { cwd, input } = {}) {
  const [cmd, ...pre] = supabaseCmd();
  const r = spawnSync(cmd, [...pre, ...args], { cwd, input, encoding: "utf8", maxBuffer: 64 * 1024 * 1024 });
  return { code: r.status ?? 1, out: r.stdout ?? "", err: r.stderr ?? "" };
}

/** Parses the JSON the CLI prints (it may be preceded by log lines). */
export function parseJson(text) {
  const i = text.indexOf("{"), j = text.indexOf("[");
  const start = i === -1 ? j : j === -1 ? i : Math.min(i, j);
  if (start === -1) throw new CliError("Unexpected output from the Supabase CLI");
  return JSON.parse(text.slice(start));
}

/** A temp "supabase project" folder holding this package's functions and config, linked to the target project. */
export function stage(ref) {
  const dir = mkdtempSync(join(tmpdir(), "smallharbor-"));
  mkdirSync(join(dir, "supabase"), { recursive: true });
  cpSync(join(BACKEND, "functions"), join(dir, "supabase/functions"), { recursive: true });
  cpSync(join(BACKEND, "config.toml"), join(dir, "supabase/config.toml"));
  const r = sb(["link", "--project-ref", ref, "--workdir", dir]);
  if (r.code !== 0) {
    rmSync(dir, { recursive: true, force: true });
    throw new CliError(`Could not link project ${ref}. Are you logged in (supabase login) and is the ref right?\n${r.err.trim()}`);
  }
  return { dir, cleanup: () => rmSync(dir, { recursive: true, force: true }) };
}

export function query(dir, sql, { file } = {}) {
  const args = ["db", "query", "--linked", "--workdir", dir, ...(file ? ["-f", file] : [sql])];
  const r = sb(args);
  if (r.code !== 0) throw new CliError(`SQL failed${file ? ` (${file})` : ""}: ${(r.err || r.out).trim().split("\n").slice(-4).join("\n")}`);
  try { return parseJson(r.out).rows ?? []; } catch { return []; }
}

export const exists = existsSync;
