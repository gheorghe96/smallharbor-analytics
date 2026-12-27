// POST /functions/v1/apple-notifications?appKey=shk_...
// App Store Connect -> App -> App Information -> App Store Server Notifications: set this URL for Production and Sandbox
// (version 2). Apple signs every notification; we verify the certificate chain to Apple Root CA G3 and check that the
// bundle id is the one registered for the app, so nothing here can be forged. Keeps subscriptions (renewed, cancelled,
// expired, refunded) current even when nobody opens the app.
import { createClient } from "npm:@supabase/supabase-js@2";
import { verifyJws } from "./verify.ts";
import { mapNotification, periodOf, toIso, type Notification, type Renewal, type Tx } from "./map.ts";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });
const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });

Deno.serve(async (req) => {
  if (req.method !== "POST") return json(405, { error: "method_not_allowed" });
  const key = new URL(req.url).searchParams.get("appKey") ?? "";
  if (!/^shk_[0-9a-f]{32}$/.test(key)) return json(400, { error: "bad_app_key" });
  const { data: app } = await db.from("analytics_apps").select("id,bundle_id").eq("app_key", key).maybeSingle();
  if (!app) return json(404, { error: "unknown_app" });
  if (!app.bundle_id) return json(409, { error: "app_has_no_bundle_id" });

  let signedPayload: string;
  try { signedPayload = (await req.json())?.signedPayload; } catch { return json(400, { error: "bad_json" }); }
  if (typeof signedPayload !== "string") return json(400, { error: "no_payload" });

  try {
    const n = await verifyJws<Notification & { data?: Record<string, string> }>(signedPayload);
    if (n.notificationType === "TEST") return json(200, { ok: "test" });
    const data = n.data ?? {};
    if (data.bundleId !== app.bundle_id) return json(403, { error: "wrong_bundle" });
    if (!data.signedTransactionInfo) return json(200, { ignored: n.notificationType });

    const tx = await verifyJws<Tx>(data.signedTransactionInfo);
    if (tx.bundleId && tx.bundleId !== app.bundle_id) return json(403, { error: "wrong_bundle" });
    const renewal = data.signedRenewalInfo ? await verifyJws<Renewal>(data.signedRenewalInfo) : null;

    const op = mapNotification(n, tx);
    if (op.op === "ignore" || !tx.originalTransactionId) return json(200, { ignored: op.op === "ignore" ? op.why : "no_transaction" });

    const env = data.environment === "Sandbox" ? "debug" : "release";
    if (op.op === "state") {
      const { error } = await db.rpc("analytics_set_subscription_state", {
        p_app: app.id, p_env: env, p_original_txn: tx.originalTransactionId, p_action: op.action, p_expires: toIso(tx.expiresDate),
      });
      if (error) throw error;
      return json(200, { ok: op.action });
    }

    const user = tx.appAccountToken && UUID.test(tx.appAccountToken) ? tx.appAccountToken : null;
    const free = op.kind === "trial_started";
    const { data: isNew, error } = await db.rpc("analytics_record_purchase", {
      p_app: app.id, p_user: user, p_env: env, p_kind: op.kind, p_product: tx.productId ?? null,
      p_amount: free ? 0 : (tx.price ?? 0) / 1000, p_currency: tx.currency ?? null, p_period: periodOf(tx),
      p_txn: op.txn, p_source: "apple", p_ts: toIso(tx.purchaseDate) ?? new Date().toISOString(),
      p_original_txn: tx.originalTransactionId, p_expires: toIso(tx.expiresDate),
      p_auto_renew: renewal ? renewal.autoRenewStatus === 1 : null,
    });
    if (error) throw error;
    return json(200, { ok: op.kind, new: isNew });
  } catch (e) {
    const msg = String((e as Error)?.message ?? e);
    // Signature / chain problems are a rejection (Apple will not retry forever); database problems ask Apple to retry.
    const rejected = ["bad_alg", "bad_x5c", "untrusted_root", "bad_chain", "bad_jws"].includes(msg);
    console.error("apple-notifications", msg);
    return json(rejected ? 401 : 500, { error: rejected ? "invalid_signature" : "server_error" });
  }
});
