import { createClient } from "npm:@supabase/supabase-js@2";
import { verifyJws } from "../apple-notifications/verify.ts";
import { getProduct, getSubscription } from "../play-notifications/google.ts";
import { type Deps, handle, type Offering } from "./handler.ts";

const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });

const appCache = new Map<string, { row: { id: string; bundle_id: string | null; package_name: string | null }; at: number }>();

const deps: Deps = {
  async app(key) {
    const hit = appCache.get(key);
    if (hit && Date.now() - hit.at < 60_000) return hit.row;
    const { data } = await db.from("analytics_apps").select("id,bundle_id,package_name").eq("app_key", key).maybeSingle();
    if (!data) return null;
    appCache.set(key, { row: data, at: Date.now() });
    return data;
  },

  async offerings(appId) {
    const { data, error } = await db.from("analytics_offerings")
      .select("key,is_current,analytics_packages(id,kind,position,apple_product_id,google_product_id)")
      .eq("app_id", appId);
    if (error) throw error;
    // product id -> the entitlement keys it grants, so the device can work out what a purchase unlocks even offline
    const { data: prods, error: e2 } = await db.from("analytics_products")
      .select("product_id,analytics_product_entitlements(analytics_entitlements(key))")
      .eq("app_id", appId);
    if (e2) throw e2;
    const grants = new Map<string, Set<string>>();
    for (const p of prods ?? []) {
      const set = grants.get(p.product_id) ?? new Set<string>();
      for (const pe of (p as any).analytics_product_entitlements ?? []) if (pe.analytics_entitlements?.key) set.add(pe.analytics_entitlements.key);
      grants.set(p.product_id, set);
    }
    const keysFor = (...ids: (string | null)[]) => [...new Set(ids.flatMap((id) => (id ? [...(grants.get(id) ?? [])] : [])))].sort();
    const all: Offering[] = (data ?? []).map((o: any) => ({
      key: o.key,
      packages: [...(o.analytics_packages ?? [])].sort((a: any, b: any) => a.position - b.position).map((p: any) => ({
        id: p.id, kind: p.kind, appleProductId: p.apple_product_id, googleProductId: p.google_product_id,
        entitlements: keysFor(p.apple_product_id, p.google_product_id),
      })),
    }));
    const cur = (data ?? []).find((o: any) => o.is_current);
    return { current: cur ? all.find((o) => o.key === cur.key) ?? null : null, all };
  },

  async entitlements(appId, env, user, account) {
    const { data, error } = await db.rpc("analytics_entitlements_for", { p_app: appId, p_env: env, p_user: user, p_account: account });
    if (error) throw error;
    return data ?? {};
  },

  async bind(a) {
    const { error } = await db.rpc("analytics_bind_subscription", {
      p_app: a.app, p_user: a.user, p_env: a.env, p_original_txn: a.originalTxn, p_product: a.product, p_period: a.period,
      p_started: a.started, p_expires: a.expires, p_auto_renew: a.autoRenew, p_trial: a.trial, p_refunded: a.refunded,
    });
    if (error) throw error;
  },

  async link(appId, account, user) {
    const { data, error } = await db.rpc("analytics_link_account", { p_app: appId, p_account: account, p_user: user });
    if (error) throw error;
    return data === true;
  },

  verify: (jws) => verifyJws(jws),
  play: Deno.env.get("PLAY_SERVICE_ACCOUNT_JSON")
    ? {
      subscription: (pkg, token) => getSubscription(Deno.env.get("PLAY_SERVICE_ACCOUNT_JSON")!, pkg, token),
      product: (pkg, productId, token) => getProduct(Deno.env.get("PLAY_SERVICE_ACCOUNT_JSON")!, pkg, productId, token),
    }
    : null,
  now: () => new Date(),
};

Deno.serve((req) => handle(req, deps));
