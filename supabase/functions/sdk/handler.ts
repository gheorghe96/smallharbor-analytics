// The purchases API used by the SDKs. One function, four routes (the last path segment picks it):
//   POST /functions/v1/sdk/offerings     { appKey }
//   POST /functions/v1/sdk/entitlements  { appKey, appUserId, accountId? }
//   POST /functions/v1/sdk/validate      { appKey, appUserId, accountId?, signedTransaction }   (iOS)
//   POST /functions/v1/sdk/login         { appKey, appUserId, accountId }
//   POST /functions/v1/sdk/credits       { appKey, appUserId, accountId? }                  (the user's own balance, read only)
// Wallet routes for the developer's own backend, authorised by a secret server key (Authorization: Bearer shs_...):
//   POST /functions/v1/sdk/credits-balance | credits-check | credits-spend | credits-refund | credits-grant
// The app key is public, so nothing here trusts a claim from the client: a purchase only counts when Apple's
// signature on the transaction verifies and the bundle id is the one registered for the app.
import type { Tx } from "../apple-notifications/map.ts";
import { periodOf, toIso } from "../apple-notifications/map.ts";
import { periodOf as playPeriodOf, productOf, toIso as playIso, type Sub } from "../play-notifications/map.ts";
import type { InApp } from "../play-notifications/google.ts";

export interface AppRow { id: string; bundle_id: string | null; package_name: string | null; credits_enabled?: boolean }
/** Android: what Google says about a purchase token. Throws Error("google_api_<status>") on API errors. */
export interface Play {
  subscription(pkg: string, token: string): Promise<Sub>;
  product(pkg: string, productId: string, token: string): Promise<InApp>;
}
export interface Entitlements { [key: string]: { active: boolean; productId: string; expiresAt: string | null; willRenew: boolean; isTrial: boolean } }
/** `credits`: what one purchase adds to the wallet (a pack, or each paid period of a subscription). `consumable`: a credit pack, bought again and again. */
export interface Offering { key: string; packages: { id: string; kind: string; appleProductId: string | null; googleProductId: string | null; entitlements: string[]; credits?: number; consumable?: boolean }[] }

export interface Balance { subscription: number; extra: number; bonus: number; total: number; nextExpiry: string | null }
/** The wallet. Present only where the deployment has it; the app must also have credits switched on. */
export interface Credits {
  productKind(appId: string, productId: string): Promise<string | null>;
  owner(appId: string, user: string | null, account: string | null): Promise<string | null>;
  balance(appId: string, owner: string): Promise<Balance>;
  spend(appId: string, owner: string, cost: number, requestId: string, reason: string | null): Promise<any>;
  refund(appId: string, owner: string, requestId: string): Promise<any>;
  bonus(appId: string, owner: string, amount: number, note: string | null, key: string | null): Promise<any>;
  grantPurchase(a: { app: string; user: string; account: string | null; env: "debug" | "release"; product: string; ref: string; subTxn: string | null }): Promise<{ granted: number }>;
}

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
  /** Secret server key -> the app it belongs to (null when unknown or revoked). */
  serverApp?(key: string): Promise<AppRow | null>;
  credits?: Credits;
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

  if (route?.startsWith("credits-")) return await serverCredits(route, req, body, d);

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

      case "credits": {
        if (!user) return json(400, { error: "bad_user" });
        if (!app.credits_enabled || !d.credits) return json(200, { enabled: false });
        const owner = await d.credits.owner(app.id, user, account);
        if (!owner) return json(400, { error: "bad_user" });
        return json(200, { enabled: true, credits: await d.credits.balance(app.id, owner), serverTime: d.now().toISOString() });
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
  const consumable = tx.type === "Consumable";
  if (tx.type !== "Auto-Renewable Subscription" && tx.type !== "Non-Consumable" && !(consumable && app.credits_enabled && d.credits)) {
    return json(400, { error: "unsupported_product_type" });
  }

  const trial = tx.offerType === 1 && !(tx.price && tx.price > 0);
  // A credit pack is not an entitlement: it only adds credits, so nothing is bound as a subscription.
  if (!consumable) await d.bind({
    app: app.id, user, env, originalTxn: tx.originalTransactionId, product: tx.productId,
    period: periodOf(tx), started: toIso(tx.purchaseDate), expires: toIso(tx.expiresDate),
    autoRenew: null, trial, refunded: !!tx.revocationDate,
  });
  if (account) await d.link(app.id, account, user);
  const credits = await creditsAfter(d, app, user, account, env, tx.productId, !trial && !tx.revocationDate ? tx.transactionId ?? null : null,
    consumable ? null : tx.originalTransactionId);
  const e = await d.entitlements(app.id, env, user, account);
  return json(200, { ...reply(e, d.now()), environment: env, ...credits });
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
  let consumable = false;
  let credits: Record<string, unknown> = {};
  if (oneTime) {
    const p = await call(() => d.play!.product(pkg, productId!, token));
    if (p instanceof Response) return p;
    env = p.purchaseType === 0 ? "debug" : "release";
    if (p.purchaseState === 2) return json(200, { ...reply(await d.entitlements(app.id, env, user, account), d.now()), environment: env, pending: true });
    consumable = app.credits_enabled === true && (await d.credits?.productKind(app.id, productId!)) === "consumable";
    if (consumable) {
      // A credit pack: grant once by order id, no entitlement. The device consumes the purchase after this succeeds.
      const credits = await creditsAfter(d, app, user, account, env, productId!, p.purchaseState === 0 ? (p.orderId ?? null) : null, null);
      if (account) await d.link(app.id, account, user);
      return json(200, { ...reply(await d.entitlements(app.id, env, user, account), d.now()), environment: env, consumable: true, ...credits });
    }
    await d.bind({
      app: app.id, user, env, originalTxn: (p.orderId ?? token).slice(0, 128), product: productId!, period: "lifetime",
      started: p.purchaseTimeMillis ? new Date(Number(p.purchaseTimeMillis)).toISOString() : null, expires: null,
      autoRenew: null, trial: false, refunded: p.purchaseState === 1,
    });
    credits = await creditsAfter(d, app, user, account, env, productId!, p.purchaseState === 0 ? (p.orderId ?? null) : null, null);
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
    credits = await creditsAfter(d, app, user, account, env, product, s.latestOrderId ?? li?.latestSuccessfulOrderId ?? null, token.slice(0, 128));
  }
  if (account) await d.link(app.id, account, user);
  const e = await d.entitlements(app.id, env, user, account);
  return json(200, { ...reply(e, d.now()), environment: env, ...credits });
}

/** After a verified payment: add its credits (once, by transaction id) and report the wallet. Nothing when the app has no wallet. */
async function creditsAfter(
  d: Deps, app: AppRow, user: string, account: string | null, env: "debug" | "release", product: string, ref: string | null, subTxn: string | null,
): Promise<{ credits?: Balance; grantedCredits?: number }> {
  if (!app.credits_enabled || !d.credits) return {};
  let granted = 0;
  if (ref) granted = (await d.credits.grantPurchase({ app: app.id, user, account, env, product, ref, subTxn })).granted;
  const owner = await d.credits.owner(app.id, user, account);
  return owner ? { credits: await d.credits.balance(app.id, owner), grantedCredits: granted } : { grantedCredits: granted };
}

const SERVER_KEY = /^shs_[0-9a-f]{32}$/;
const isCost = (n: unknown): n is number => typeof n === "number" && Number.isInteger(n) && n > 0 && n <= 1_000_000;
const isReq = (s: unknown): s is string => typeof s === "string" && s.length >= 1 && s.length <= 128;

/**
 * The wallet API for the developer's own backend. The secret server key authorises it; nothing here trusts the app.
 * Wallet = the account id when given, otherwise the user id (an anonymous user, or one linked to an account).
 */
async function serverCredits(route: string, req: Request, body: any, d: Deps): Promise<Response> {
  if (!d.serverApp || !d.credits) return json(503, { error: "credits_not_available" });
  const auth = req.headers.get("authorization") ?? "";
  const key = auth.startsWith("Bearer ") ? auth.slice(7).trim() : "";
  if (!SERVER_KEY.test(key)) return json(401, { error: "bad_server_key" });
  const app = await d.serverApp(key);
  if (!app) return json(401, { error: "bad_server_key" });
  if (!app.credits_enabled) return json(409, { error: "credits_disabled" });

  const account: string | null = typeof body?.accountId === "string" && body.accountId.length >= 1 && body.accountId.length <= 128 ? body.accountId : null;
  const user: string | null = typeof body?.userId === "string" && UUID.test(body.userId) ? body.userId.toLowerCase() : null;
  if (!account && !user) return json(400, { error: "bad_user", hint: "send accountId, or userId (the app user id)" });
  const owner = await d.credits.owner(app.id, user, account);
  if (!owner) return json(400, { error: "bad_user" });

  try {
    switch (route) {
      case "credits-balance":
        return json(200, { balance: await d.credits.balance(app.id, owner) });

      case "credits-check": {
        if (!isCost(body?.cost)) return json(400, { error: "bad_cost" });
        const b = await d.credits.balance(app.id, owner);
        return json(200, { ok: b.total >= body.cost, balance: b, shortBy: Math.max(body.cost - b.total, 0) });
      }

      case "credits-spend": {
        if (!isCost(body?.cost)) return json(400, { error: "bad_cost" });
        if (!isReq(body?.requestId)) return json(400, { error: "bad_request_id" });
        const r = await d.credits.spend(app.id, owner, body.cost, body.requestId, typeof body?.reason === "string" ? body.reason : null);
        return json(r.ok ? 200 : r.error === "insufficient_credits" ? 402 : r.error === "request_conflict" ? 409 : r.status === "refunded" ? 409 : 400, r);
      }

      case "credits-refund": {
        if (!isReq(body?.requestId)) return json(400, { error: "bad_request_id" });
        const r = await d.credits.refund(app.id, owner, body.requestId);
        return json(r.ok ? 200 : r.error === "unknown_request" ? 404 : 400, r);
      }

      case "credits-grant": {
        if (!isCost(body?.amount)) return json(400, { error: "bad_amount" });
        const r = await d.credits.bonus(app.id, owner, body.amount, typeof body?.note === "string" ? body.note : null, typeof body?.key === "string" ? body.key : null);
        return json(r.ok ? 200 : 400, r);
      }

      default:
        return json(404, { error: "unknown_route" });
    }
  } catch (err) {
    console.error("sdk", route, String((err as Error)?.message ?? err));
    return json(500, { error: "server_error" });
  }
}
