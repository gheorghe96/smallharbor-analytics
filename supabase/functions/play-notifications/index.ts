// POST /functions/v1/play-notifications?appKey=shk_...&token=<PLAY_PUSH_TOKEN>
// Target of a Google Cloud Pub/Sub PUSH subscription on the topic set in Play Console -> Monetization setup ->
// Real-time developer notifications. A notification only carries the purchase token, so we ask the Google Play
// Developer API (service account in the PLAY_SERVICE_ACCOUNT_JSON secret) what the purchase looks like now, then record it
// with the same database functions the App Store path uses. Keeps Android subscriptions (renewed, cancelled, expired,
// refunded) current even when nobody opens the app. Refunds of one-time products (lifetime) arrive as voided-purchase notifications.
// A lifetime purchase itself is reported by the app only; its refund is matched to that purchase by order id.
import { createClient } from "npm:@supabase/supabase-js@2";
import { getSubscription } from "./google.ts";
import { amountOf, envOf, mapSubscription, mapVoided, periodOf, productOf, SUBSCRIPTION_TYPES, toIso, userOf } from "./map.ts";

const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });
const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
// Google tells us whether a purchase was made by a license tester (testPurchase): those are 'debug', everything else 'release'.
// This matches the environment the app's own validation records, so notifications land on the same subscription row.
type Env = "debug" | "release";

async function log(app: string, f: {
  uuid?: string; type?: string; subtype?: string; product?: string; orig?: string; txn?: string;
  user?: string | null; result: string; detail?: string; env?: Env;
}) {
  try {
    await db.rpc("analytics_log_notification", {
      p_app: app, p_env: f.env ?? "release", p_uuid: f.uuid ?? null, p_type: f.type ?? null, p_subtype: f.subtype ?? null,
      p_product: f.product ?? null, p_original_txn: f.orig ?? null, p_txn: f.txn ?? null, p_user: f.user ?? null,
      p_result: f.result, p_detail: f.detail ?? null, p_source: "play",
    });
  } catch (_) { /* logging must never break processing */ }
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json(405, { error: "method_not_allowed" });
  const url = new URL(req.url);
  const key = url.searchParams.get("appKey") ?? "";
  if (!/^shk_[0-9a-f]{32}$/.test(key)) return json(400, { error: "bad_app_key" });
  const expected = Deno.env.get("PLAY_PUSH_TOKEN");
  if (!expected) return json(503, { error: "not_configured" });
  const { data: app } = await db.from("analytics_apps").select("id,bundle_id").eq("app_key", key).maybeSingle();
  if (!app) return json(404, { error: "unknown_app" });
  if (!app.bundle_id) return json(409, { error: "app_has_no_bundle_id" });
  if (url.searchParams.get("token") !== expected) {
    await log(app.id, { result: "rejected", detail: "bad push token" });
    return json(401, { error: "unauthorized" });
  }

  const info: Parameters<typeof log>[1] = { result: "error" };
  try {
    // Pub/Sub push envelope: { message: { data: base64(JSON), messageId }, subscription }
    let envelope: { message?: { data?: string; messageId?: string } };
    try { envelope = await req.json(); } catch { return json(400, { error: "bad_json" }); }
    const msg = envelope.message;
    if (!msg?.data) return json(400, { error: "no_message" });
    info.uuid = msg.messageId;
    let note: Record<string, any>;
    try { note = JSON.parse(new TextDecoder().decode(Uint8Array.from(atob(msg.data), (c) => c.charCodeAt(0)))); }
    catch { await log(app.id, { ...info, result: "rejected", detail: "bad payload" }); return json(200, { rejected: "bad_payload" }); }

    // Permanently unusable messages are acknowledged (2xx) so Pub/Sub does not redeliver them for days.
    if (note.packageName !== app.bundle_id) {
      await log(app.id, { ...info, result: "rejected", detail: `package ${note.packageName} is not ${app.bundle_id}` });
      return json(200, { rejected: "wrong_package" });
    }
    if (note.testNotification) {
      await log(app.id, { ...info, type: "TEST", result: "ignored", detail: "test notification" });
      return json(200, { ok: "test" });
    }
    const vp = note.voidedPurchaseNotification;
    if (vp) {
      // A refunded or charged-back purchase. For one-time products (lifetime) there is no REVOKED notification, so this is the
      // only signal. The purchase is matched by Google's order id, which is what the app reports as the transaction id.
      info.type = "VOIDED_PURCHASE";
      const act = mapVoided(vp);
      if (act.op === "ignore") {
        await log(app.id, { ...info, result: "ignored", detail: act.why });
        return json(200, { ignored: act.why });
      }
      info.txn = act.orderId; info.orig = act.orderId;
      const { data: orig, error: oerr } = await db.from("analytics_purchases")
        .select("user_id,product_id,amount,currency,period,environment")
        .eq("app_id", app.id).eq("kind", "purchase").eq("transaction_id", act.orderId)
        .order("environment").limit(1).maybeSingle();   // the purchase carries its own environment (debug for license testers)
      if (oerr) throw oerr;
      if (!orig) {
        // Never reported by the app (or reported under another id): nothing to subtract.
        await log(app.id, { ...info, result: "ignored", detail: "no recorded purchase for this order" });
        return json(200, { ignored: "unknown_order" });
      }
      const penv: Env = orig.environment === "debug" ? "debug" : "release";
      info.user = orig.user_id; info.product = orig.product_id ?? undefined; info.env = penv;
      const when = note.eventTimeMillis ? new Date(Number(note.eventTimeMillis)).toISOString() : new Date().toISOString();
      const { data: isNew, error } = await db.rpc("analytics_record_purchase", {
        p_app: app.id, p_user: orig.user_id, p_env: penv, p_kind: "refund", p_product: orig.product_id,
        p_amount: Number(orig.amount), p_currency: orig.currency, p_period: orig.period ?? "lifetime",
        p_txn: act.orderId, p_source: "play", p_ts: when, p_original_txn: act.orderId, p_expires: null, p_auto_renew: null,
      });
      if (error) throw error;
      await log(app.id, { ...info, result: isNew ? "recorded" : "duplicate", detail: "refund (one-time)" });
      return json(200, { ok: "refund", new: isNew });
    }

    const sn = note.subscriptionNotification;
    if (!sn?.purchaseToken) {
      const what = note.oneTimeProductNotification ? "ONE_TIME_PRODUCT" : "OTHER";
      await log(app.id, { ...info, type: what, result: "ignored", detail: "not a subscription notification" });
      return json(200, { ignored: what });
    }

    const type = Number(sn.notificationType);
    info.type = SUBSCRIPTION_TYPES[type] ?? `type_${type}`;
    const orig = String(sn.purchaseToken).slice(0, 128);   // same key the app uses for the subscription
    info.orig = orig;
    const op = mapSubscription(type);
    if (op.op === "ignore") {
      await log(app.id, { ...info, result: "ignored", detail: op.why });
      return json(200, { ignored: op.why });
    }

    const saJson = Deno.env.get("PLAY_SERVICE_ACCOUNT_JSON");
    if (!saJson) { await log(app.id, { ...info, result: "error", detail: "service account not configured" }); return json(503, { error: "not_configured" }); }
    let sub;
    try { sub = await getSubscription(saJson, app.bundle_id, sn.purchaseToken); }
    catch (e) {
      const m = String((e as Error)?.message ?? e);
      // The purchase is unknown to Google (old or invalid token): nothing to retry.
      if (/google_api_(400|404|410)$/.test(m)) { await log(app.id, { ...info, result: "error", detail: m }); return json(200, { error: m }); }
      throw e;
    }

    const ENV: Env = envOf(sub);
    info.env = ENV;
    const li = sub.lineItems?.[0];
    const user = userOf(sub);
    const expires = toIso(li?.expiryTime);
    const product = productOf(sub, sn.subscriptionId);
    info.user = user; info.product = product ?? undefined;
    const txn = sub.latestOrderId ?? li?.latestSuccessfulOrderId;
    info.txn = txn;

    if (op.op === "state") {
      const { data: changed, error } = await db.rpc("analytics_set_subscription_state", {
        p_app: app.id, p_env: ENV, p_original_txn: orig, p_action: op.action, p_expires: expires,
      });
      if (error) throw error;
      await log(app.id, { ...info, result: changed ? "updated" : "no_change", detail: op.action });
      return json(200, { ok: op.action });
    }

    if (!txn) { await log(app.id, { ...info, result: "ignored", detail: "no order id" }); return json(200, { ignored: "no_order" }); }
    const eventAt = note.eventTimeMillis ? new Date(Number(note.eventTimeMillis)).toISOString() : new Date().toISOString();
    const price = li?.autoRenewingPlan?.recurringPrice;
    const { data: isNew, error } = await db.rpc("analytics_record_purchase", {
      p_app: app.id, p_user: user, p_env: ENV, p_kind: op.kind, p_product: product,
      p_amount: amountOf(price), p_currency: price?.currencyCode ?? null, p_period: periodOf(sub),
      p_txn: txn, p_source: "play", p_ts: op.kind === "purchase" ? (toIso(sub.startTime) ?? eventAt) : eventAt,
      p_original_txn: orig, p_expires: expires, p_auto_renew: li?.autoRenewingPlan?.autoRenewEnabled ?? null,
    });
    if (error) throw error;
    // The app only estimates the end date; Google knows the real one.
    if (op.kind !== "refund" && expires) {
      await db.rpc("analytics_set_subscription_state", { p_app: app.id, p_env: ENV, p_original_txn: orig, p_action: "set_expiry", p_expires: expires });
    }
    await log(app.id, { ...info, result: isNew ? "recorded" : "duplicate", detail: op.kind });
    return json(200, { ok: op.kind, new: isNew });
  } catch (e) {
    const msg = String((e as Error)?.message ?? e);
    console.error("play-notifications", msg);
    await log(app.id, { ...info, result: "error", detail: msg });
    return json(500, { error: "server_error" });   // Pub/Sub redelivers with backoff
  }
});
