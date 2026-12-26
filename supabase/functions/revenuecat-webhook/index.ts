// POST /functions/v1/revenuecat-webhook?appKey=shk_...
// RevenueCat -> Integrations -> Webhooks: URL above, Authorization header value "Bearer <REVENUECAT_WEBHOOK_SECRET>".
// Accurate server-side revenue: first purchases, trials, renewals, refunds and cancellations, even when the app is closed.
// The purchase is attached to the analytics user through the RevenueCat subscriber attribute
// "$smallharborUserId" (set it with Purchases.setAttributes, see the SDK README); otherwise it is still counted, just unattributed.
import { createClient } from "npm:@supabase/supabase-js@2";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { persistSession: false },
});
const secret = Deno.env.get("REVENUECAT_WEBHOOK_SECRET") ?? "";

function safeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let r = 0;
  for (let i = 0; i < a.length; i++) r |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return r === 0;
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json(405, { error: "method_not_allowed" });
  if (!secret || !safeEqual(req.headers.get("authorization") ?? "", `Bearer ${secret}`)) {
    return json(401, { error: "unauthorized" });
  }
  const key = new URL(req.url).searchParams.get("appKey") ?? "";
  if (!/^shk_[0-9a-f]{32}$/.test(key)) return json(400, { error: "bad_app_key" });
  const { data: app } = await db.from("analytics_apps").select("id").eq("app_key", key).maybeSingle();
  if (!app) return json(404, { error: "unknown_app" });

  let body: any;
  try { body = await req.json(); } catch { return json(400, { error: "bad_json" }); }
  const e = body?.event;
  if (!e || typeof e.type !== "string") return json(400, { error: "bad_event" });

  let kind: string | null = null;
  switch (e.type) {
    case "INITIAL_PURCHASE": kind = e.period_type === "TRIAL" ? "trial_started" : "purchase"; break;
    case "NON_RENEWING_PURCHASE": kind = "purchase"; break;
    case "RENEWAL": kind = "renewal"; break;
    case "CANCELLATION": kind = e.cancel_reason === "CUSTOMER_SUPPORT" ? "refund" : "cancel"; break;
    default: return json(200, { ignored: e.type });
  }

  const attr = e.subscriber_attributes?.["$smallharborUserId"]?.value;
  const user = [attr, e.app_user_id, e.original_app_user_id].find((v) => typeof v === "string" && UUID.test(v)) ?? null;
  const amount = Math.abs(Number(e.price_in_purchased_currency ?? e.price ?? 0)) || 0;
  const currency = e.currency ?? (e.price_in_purchased_currency == null ? "USD" : null);
  const ts = new Date(Number(e.purchased_at_ms ?? e.event_timestamp_ms ?? Date.now())).toISOString();

  const { data, error } = await db.rpc("analytics_record_purchase", {
    p_app: app.id,
    p_user: user,
    p_env: e.environment === "SANDBOX" ? "debug" : "release",
    p_kind: kind,
    p_product: e.product_id ?? null,
    p_amount: amount,
    p_currency: currency,
    p_period: e.period_type === "TRIAL" ? "trial" : null,
    p_txn: String(e.transaction_id ?? e.id ?? ""),
    p_source: "revenuecat",
    p_ts: ts,
  });
  if (error) {
    console.error("record_purchase failed", error.message);
    return json(500, { error: "failed" });
  }
  return json(200, { recorded: data === true, kind });
});
