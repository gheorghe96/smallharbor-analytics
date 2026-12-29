// Copies the backend (migrations + edge functions) and a connection-less build of the dashboard into this package,
// so the published CLI is self-contained. Source of truth stays in ../supabase and ../dashboard.
import { cpSync, rmSync, mkdirSync, readdirSync, statSync, writeFileSync, readFileSync, existsSync } from "node:fs";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import { spawnSync } from "node:child_process";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const repo = join(root, "..");
const pkg = JSON.parse(readFileSync(join(root, "package.json"), "utf8"));

rmSync(join(root, "backend"), { recursive: true, force: true });
rmSync(join(root, "dashboard"), { recursive: true, force: true });
mkdirSync(join(root, "backend"), { recursive: true });

cpSync(join(repo, "supabase/migrations"), join(root, "backend/migrations"), { recursive: true });
cpSync(join(repo, "supabase/functions"), join(root, "backend/functions"), {
  recursive: true,
  filter: (src) => !/_test\.ts$/.test(src),
});
cpSync(join(repo, "supabase/config.toml"), join(root, "backend/config.toml"));
writeFileSync(join(root, "backend/VERSION"), pkg.version + "\n");

const build = spawnSync("npm", ["run", "build:public"], { cwd: join(repo, "dashboard"), stdio: "inherit" });
if (build.status !== 0) { console.error("dashboard build failed"); process.exit(1); }
cpSync(join(repo, "dashboard/dist"), join(root, "dashboard"), { recursive: true });

const count = (d) => readdirSync(d).filter((f) => statSync(join(d, f)).isFile()).length;
console.log(`bundled ${count(join(root, "backend/migrations"))} migrations, ${readdirSync(join(root, "backend/functions")).length} functions, dashboard ${existsSync(join(root, "dashboard/index.html")) ? "ok" : "MISSING"}`);
