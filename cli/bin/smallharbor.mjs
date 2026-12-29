#!/usr/bin/env node
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { parseArgs, CliError, PKG_ROOT } from "../lib/util.mjs";
import { init, update, status, play } from "../lib/install.mjs";
import { serveDashboard } from "../lib/serve.mjs";

const HELP = `smallharbor: analytics, subscriptions and entitlements in your own Supabase project

Usage
  smallharbor init   --project-ref <ref> --email <you@example.com>   install into a Supabase project
  smallharbor update --project-ref <ref>                              apply new migrations and redeploy functions
  smallharbor status --project-ref <ref>                              check what is installed
  smallharbor play   --project-ref <ref> --service-account key.json   set the Google Play validation secret
  smallharbor dashboard [--port 4173]                                 run the dashboard on your machine

Before you start: create a free project at supabase.com, then \`supabase login\` (https://supabase.com/docs/guides/cli).
The project ref is the 20-letter id in its URL. Set SMALLHARBOR_PROJECT_REF to skip --project-ref.`;

const [cmd, ...rest] = process.argv.slice(2);
const opts = parseArgs(rest);
try {
  if (!cmd || cmd === "help" || opts.help) console.log(HELP);
  else if (cmd === "--version" || cmd === "version") console.log(JSON.parse(readFileSync(join(PKG_ROOT, "package.json"), "utf8")).version);
  else if (cmd === "init") await init(opts);
  else if (cmd === "update") await update(opts);
  else if (cmd === "status") await status(opts);
  else if (cmd === "play") await play(opts);
  else if (cmd === "dashboard") {
    const port = Number(opts.port) || 4173;
    await serveDashboard(port);
    console.log(`Dashboard running at http://localhost:${port}/dashboard/  (Ctrl+C to stop)`);
  } else { console.error(`Unknown command: ${cmd}\n`); console.log(HELP); process.exitCode = 1; }
} catch (e) {
  console.error(e instanceof CliError ? `\nError: ${e.message}` : e);
  process.exitCode = 1;
}
