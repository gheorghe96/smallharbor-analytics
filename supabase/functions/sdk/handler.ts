// The purchases API used by the SDKs. One function, four routes (the last path segment picks it):
//   POST /functions/v1/sdk/offerings     { appKey }
//   POST /functions/v1/sdk/entitlements  { appKey, appUserId, accountId? }
//   POST /functions/v1/sdk/validate      { appKey, appUserId, accountId?, signedTransaction }   (iOS)
//   POST /functions/v1/sdk/login         { appKey, appUserId, accountId }
// The app key is public, so nothing here trusts a claim from the client: a purchase only counts when Apple's
// signature on the transaction verifies and the bundle id is the one registered for the app.
import type { Tx } from "../apple-notifications/map.ts";
import { periodOf, toIso } from "../apple-notifications/map.ts";
import { periodOf as playPeriodOf, productOf, toIso as playIso, type Sub } from "../play-notifications/map.ts";
import type { InApp } from "../play-notifications/google.ts";

export interface AppRow { id: string; bundle_id: string | null; package_name: string | null }
/** Android: what Google says about a purchase token. Throws Error("google_api_<status>") on API errors. */
export interface Play {
  subscription(pkg: string, token: string): Promise<Sub>;
  product(pkg: string, productId: string, token: string): Promise<InApp>;
}
export interface Entitlements { [key: string]: { active: boolean; productId: string; expiresAt: string | null; willRenew: boolean; isTrial: boolean } }
export interface Offering { key: string; packages: { id: string; kind: string; appleProductId: string | null; googleProductId: string | null; entitlements: string[] }[] }

export interface Deps {
  app(key: string): Promise<AppRow | null>;
  offerings(appId: string): Promise<{ current: Offering | null; all: Offering[] }>;
  entitlements(appId: string, env: "debug" | "release", user: string, account: string | null): Promise<Entitlements>;
  bind(args: {
    app: string; user: string; env: "debug" | "release"; originalTxn: string; product: string; period: string | null;
    started: string | null; expires: string | null; autoRenew: boolean | null; trial: boolean; refunded: boolean;
  }): Promise<void>;
  link(appId: string, account: string, user: string): Promise<boolean>;
  /** Verifies an App Store signed JWS and returns its payload; throws on any problem. */
  verify(jws: string): Promise<Tx & { environment?: string }>;
  /** null when the Play service account is not configured. */
  play: Play | null;
  now(): Date;
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "content-type, authorization, apikey",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "content-type": "application/json" } });

const MAX_JWS = 24 * 1024;
const CACHE_MAX_MS = 7 * 24 * 3600 * 1000;

/** How long a device may trust this answer while offline: until the first entitlement ends, at most a week. */
export function cacheUntil(e: Entitlements, now: Date): string {
  let until = now.getTime() + CACHE_MAX_MS;
  for (const v of Object.values(e)) if (v.expiresAt) until = Math.min(until, Date.parse(v.expiresAt));
  return new Date(Math.max(until, now.getTime())).toISOString();
}

const reply = (e: Entitlements, now: Date) => ({ entitlements: e, serverTime: now.toISOString(), cacheUntil: cacheUntil(e, now) });
const envOf = (b: any): "debug" | "release" => (b?.environment === "debug" ? "debug" : "release");

export async function handle(req: Request, d: Deps): Promise<Response> {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
  if (req.method !== "POST") return json(405, { error: "method_not_allowed" });
  const route = new URL(req.url).pathname.replace(/\/+$/, "").split("/").pop();

  let body: any;
  try { body = await req.json(); } catch { return json(400, { error: "bad_json" }); }

  const key = typeof body?.appKey === "string" ? body.appKey : "";
  if (!/^shk_[0-9a-f]{32}$/.test(key)) return json(401, { error: "bad_app_key" });
  const app = await d.app(key);
  if (!app) return json(401, { error: "unknown_app" });

  const account: string | null = typeof body?.accountId === "string" && body.accountId.length >= 1 && body.accountId.length <= 128
    ? body.accountId : null;
  const user: string | null = typeof body?.appUserId === "string" && UUID.test(body.appUserId) ? body.appUserId.toLowerCase() : null;

  try {
    switch (route) {
      case "offerings": {
        const o = await d.offerings(app.id);
        return json(200, { current: o.current, offerings: o.all });
      }

      case "entitlements": {
        if (!user) return json(400, { error: "bad_user" });
        const e = await d.entitlements(app.id, envOf(body), user, account);
        return json(200, reply(e, d.now()));
      }

      case "login": {
        if (!user) return json(400, { error: "bad_user" });
        if (!account) return json(400, { error: "bad_account" });
        const ok = await d.link(app.id, account, user);
        if (!ok) return json(409, { error: "too_many_devices" });
        const e = await d.entitlements(app.id, envOf(body), user, account);
        return json(200, reply(e, d.now()));
      }

      case "validate": {
        if (!user) return json(400, { error: "bad_user" });
        if (typeof body?.signedTransaction === "string") return await validateApple(body, app, user, account, d);
        if (typeof body?.purchaseToken === "string") return await validateGoogle(body, app, user, account, d);
        return json(400, { error: "no_transaction" });
      }

      default:
        return json(404, { error: "unknown_route" });
    }
  } catch (err) {
    console.error("sdk", route, String((err as Error)?.message ?? err));
    return json(500, { error: "server_error" });
  }
}

async function validateApple(body: any, app: AppRow, user: string, account: string | null, d: Deps): Promise<Response> {
  const jws = body.signedTransaction as string;
  if (jws.length === 0 || jws.length > MAX_JWS) return json(400, { error: "no_transaction" });
  if (!app.bundle_id) return json(409, { error: "app_has_no_bundle_id" });

  let tx: Tx & { environment?: string };
  try { tx = await d.verify(jws); } catch { return json(401, { error: "invalid_signature" }); }

  if (tx.bundleId !== app.bundle_id) return json(403, { error: "wrong_bundle" });
  // The environment comes from the signed transaction, never from the client.
  const env = tx.environment === "Production" ? "release" : tx.environment === "Sandbox" ? "debug" : null;
  if (!env) return json(400, { error: "unsupported_environment" });
  if (!tx.originalTransactionId || !tx.productId) return json(400, { error: "incomplete_transaction" });
  if (tx.type !== "Auto-Renewable Subscription" && tx.type !== "Non-Consumable") return json(400, { error: "unsupported_product_type" });

  const trial = tx.offerType === 1 && !(tx.price && tx.price > 0);
  await d.bind({
    app: app.id, user, env, originalTxn: tx.originalTransactionId, product: tx.productId,
    period: periodOf(tx), started: toIso(tx.purchaseDate), expires: toIso(tx.expiresDate),
    autoRenew: null, trial, refunded: !!tx.revocationDate,
  });
  if (account) await d.link(app.id, account, user);
  const e = await d.entitlements(app.id, env, user, account);
  return json(200, { ...reply(e, d.now()), environment: env });
}

const PENDING = new Set(["SUBSCRIPTION_STATE_PENDING", "SUBSCRIPTION_STATE_PENDING_PURCHASE_CANCELED", "SUBSCRIPTION_STATE_UNSPECIFIED"]);

/**
 * Google Play: the device sends the purchase token; we ask Google what it is. A subscription is keyed by its purchase
 * token (the same key the Play notifications use) and named "<productId>:<basePlanId>" (same as the notifications).
 * A one-time product (lifetime) is keyed by its order id.
 */
async function validateGoogle(body: any, app: AppRow, user: string, account: string | null, d: Deps): Promise<Response> {
  const token = body.purchaseToken as string;
  if (token.length === 0 || token.length > 4096) return json(400, { error: "no_transaction" });
  const pkg = app.package_name ?? app.bundle_id;
  if (!pkg) return json(409, { error: "app_has_no_package_name" });
  if (!d.play) return json(503, { error: "play_not_configured" });
  const oneTime = body.productType === "inapp";
  const productId = typeof body.productId === "string" ? body.productId.slice(0, 128) : null;
  if (oneTime && !productId) return json(400, { error: "no_product" });

  const call = async <T>(f: () => Promise<T>): Promise<T | Response> => {
    try { return await f(); } catch (e) {
      const m = String((e as Error)?.message ?? e);
      if (/google_api_(400|404|410)$/.test(m)) return json(400, { error: "invalid_purchase" });
      console.error("sdk play", m);
      return json(503, { error: "store_unavailable" });
    }
  };

  let env: "debug" | "release";
  if (oneTime) {
    const p = await call(() => d.play!.product(pkg, productId!, token));
    if (p instanceof Response) return p;
    env = p.purchaseType === 0 ? "debug" : "release";
    if (p.purchaseState === 2) return json(200, { ...reply(await d.entitlements(app.id, env, user, account), d.now()), environment: env, pending: true });
    await d.bind({
      app: app.id, user, env, originalTxn: (p.orderId ?? token).slice(0, 128), product: productId!, period: "lifetime",
      started: p.purchaseTimeMillis ? new Date(Number(p.purchaseTimeMillis)).toISOString() : null, expires: null,
      autoRenew: null, trial: false, refunded: p.purchaseState === 1,
    });
  } else {
    const s = await call(() => d.play!.subscription(pkg, token));
    if (s instanceof Response) return s;
    env = s.testPurchase ? "debug" : "release";
    if (PENDING.has(s.subscriptionState ?? "")) return json(200, { ...reply(await d.entitlements(app.id, env, user, account), d.now()), environment: env, pending: true });
    const li = s.lineItems?.[0];
    const product = productOf(s, productId ?? undefined);
    if (!product) return json(400, { error: "incomplete_purchase" });
    await d.bind({
      app: app.id, user, env, originalTxn: token.slice(0, 128), product, period: playPeriodOf(s),
      started: playIso(s.startTime), expires: playIso(li?.expiryTime), autoRenew: li?.autoRenewingPlan?.autoRenewEnabled ?? null,
      trial: false, refunded: false,
    });
  }
  if (account) await d.link(app.id, account, user);
  const e = await d.entitlements(app.id, env, user, account);
  return json(200, { ...reply(e, d.now()), environment: env });
}
