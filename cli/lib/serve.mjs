import { createServer } from "node:http";
import { readFile, stat } from "node:fs/promises";
import { join, normalize, extname, sep } from "node:path";
import { DASHBOARD, CliError, exists } from "./util.mjs";

const TYPES = { ".html": "text/html; charset=utf-8", ".js": "text/javascript", ".css": "text/css", ".svg": "image/svg+xml", ".json": "application/json", ".png": "image/png", ".ico": "image/x-icon", ".woff2": "font/woff2", ".map": "application/json" };

/** Resolves a request path under the dashboard folder, or null if it would escape it. */
export function resolvePath(root, urlPath) {
  let p;
  try { p = decodeURIComponent(urlPath.split("?")[0]); } catch { return null; }
  if (p.includes("\0")) return null;
  const rel = p.replace(/^\/dashboard\/?/, "");
  const full = normalize(join(root, rel || "index.html"));
  return full === root || full.startsWith(root + sep) ? full : null;
}

export function serveDashboard(port = 4173) {
  if (!exists(join(DASHBOARD, "index.html"))) throw new CliError("The dashboard is not bundled in this install. Reinstall @smallharbor/cli.");
  const server = createServer(async (req, res) => {
    if (req.url === "/" || req.url === "") { res.writeHead(302, { location: "/dashboard/" }); return res.end(); }
    const full = resolvePath(DASHBOARD, req.url ?? "/");
    if (!full) { res.writeHead(400); return res.end("bad path"); }
    try {
      const target = (await stat(full)).isDirectory() ? join(full, "index.html") : full;
      const body = await readFile(target);
      res.writeHead(200, { "content-type": TYPES[extname(target)] ?? "application/octet-stream", "cache-control": "no-store" });
      res.end(body);
    } catch { res.writeHead(404); res.end("not found"); }
  });
  return new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(port, "127.0.0.1", () => resolve(server));   // loopback only
  });
}
