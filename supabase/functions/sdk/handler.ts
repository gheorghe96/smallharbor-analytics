// The purchases API used by the SDKs. One function, four routes (the last path segment picks it):
//   POST /functions/v1/sdk/offerings     { appKey }
//   POST /functions/v1/sdk/entitlements  { appKey, appUserId, accountId? }
//   POST /functions/v1/sdk/validate      { appKey, appUserId, accountId?, signedTransaction }   (iOS)
//   POST /functions/v1/sdk/login         { appKey, appUserId, accountId }
// The app key is public, so nothing here trusts a claim from the client: a purchase only counts when Apple's
// signature on the transaction verifies and the bundle id is the one registered for the app.
import type { Tx } from "../apple-notifications/map.ts";
import { periodOf, toIso } from "../apple-notifications/map.ts";

export interface AppRow { id: string; bundle_id: string | null; package_name: string | null }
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
        const jws = body?.signedTransaction;
        if (typeof jws !== "string" || jws.length === 0 || jws.length > MAX_JWS) return json(400, { error: "no_transaction" });
        if (!app.bundle_id) return json(409, { error: "app_has_no_bundle_id" });

        let tx: Tx & { environment?: string };
        try { tx = await d.verify(jws); } catch { return json(401, { error: "invalid_signature" }); }

        if (tx.bundleId !== app.bundle_id) return json(403, { error: "wrong_bundle" });
        // The environment comes from the signed transaction, never from the client: sandbox purchases can only
        // ever unlock the debug side of the dashboard.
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

      default:
        return json(404, { error: "unknown_route" });
    }
  } catch (err) {
    console.error("sdk", route, String((err as Error)?.message ?? err));
    return json(500, { error: "server_error" });
  }
}
