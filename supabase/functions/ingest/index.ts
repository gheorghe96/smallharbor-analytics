// POST /functions/v1/ingest
// Body: { appKey, user: { id, platform?, osVersion?, appVersion?, deviceModel?, locale?, props? },
//         events: [{ name, screen?, sessionId?, props?, ts? }] }
import { createClient } from "npm:@supabase/supabase-js@2";

const MAX_EVENTS = 100;
const MAX_BODY = 256 * 1024;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "content-type, authorization, apikey",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "content-type": "application/json" } });

const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { persistSession: false },
});

// app_key -> app id cache (per warm instance)
const appCache = new Map<string, { id: string; at: number }>();

async function resolveApp(key: string): Promise<string | null> {
  const hit = appCache.get(key);
  if (hit && Date.now() - hit.at < 60_000) return hit.id;
  const { data } = await db.from("analytics_apps").select("id").eq("app_key", key).maybeSingle();
  if (!data) return null;
  appCache.set(key, { id: data.id, at: Date.now() });
  return data.id;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
  if (req.method !== "POST") return json(405, { error: "method_not_allowed" });

  const raw = await req.text();
  if (raw.length > MAX_BODY) return json(413, { error: "too_large" });

  let body: any;
  try { body = JSON.parse(raw); } catch { return json(400, { error: "bad_json" }); }

  const key = typeof body?.appKey === "string" ? body.appKey : "";
  const user = body?.user;
  const events = Array.isArray(body?.events) ? body.events.slice(0, MAX_EVENTS) : [];
  if (!/^shk_[0-9a-f]{32}$/.test(key)) return json(401, { error: "bad_app_key" });
  if (!user || typeof user.id !== "string" || !UUID.test(user.id)) return json(400, { error: "bad_user" });
  if (events.length === 0) return json(200, { accepted: 0 });

  const appId = await resolveApp(key);
  if (!appId) return json(401, { error: "unknown_app" });

  // Keep props small: drop oversized property blobs.
  const clean = events.map((e: any) => ({
    ...e,
    props: JSON.stringify(e?.props ?? {}).length <= 4096 ? e?.props ?? {} : {},
  }));
  const userProps = JSON.stringify(user.props ?? {}).length <= 4096 ? user.props ?? {} : {};

  const country = req.headers.get("cf-ipcountry");
  const { data, error } = await db.rpc("analytics_ingest_batch", {
    p_app_id: appId,
    p_user: { ...user, props: userProps },
    p_events: clean,
    p_country: country && country.length === 2 && country !== "XX" ? country : null,
    p_environment: body?.environment === "debug" ? "debug" : "release",
  });
  if (error) {
    console.error("ingest_batch failed", error.message);
    return json(500, { error: "ingest_failed" });
  }
  return json(200, { accepted: data });
});
