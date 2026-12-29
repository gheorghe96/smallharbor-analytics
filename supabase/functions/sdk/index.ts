import { createClient } from "npm:@supabase/supabase-js@2";
import { verifyJws } from "../apple-notifications/verify.ts";
import { getProduct, getSubscription } from "../play-notifications/google.ts";
import { type Balance, type Credits, type Deps, handle, type Offering } from "./handler.ts";

const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });

type AppRow = { id: string; bundle_id: string | null; package_name: string | null; credits_enabled: boolean };
const appCache = new Map<string, { row: AppRow; at: number }>();

const rpc = async (fn: string, args: Record<string, unknown>) => {
  const { data, error } = await db.rpc(fn, args);
  if (error) throw error;
  return data;
};

const credits: Credits = {
  async productKind(appId, productId) {
    const { data } = await db.from("analytics_products").select("kind").eq("app_id", appId).eq("product_id", productId).limit(1).maybeSingle();
    return data?.kind ?? null;
  },
  owner: (app, user, account) => rpc("analytics_credits_owner", { p_app: app, p_user: user, p_account: account }),
  balance: (app, owner) => rpc("analytics_credits_balance", { p_app: app, p_owner: owner }) as Promise<Balance>,
  spend: (app, owner, cost, requestId, reason) => rpc("analytics_credits_spend", { p_app: app, p_owner: owner, p_cost: cost, p_request: requestId, p_reason: reason }),
  refund: (app, owner, requestId) => rpc("analytics_credits_refund", { p_app: app, p_owner: owner, p_request: requestId }),
  bonus: (app, owner, amount, note, key) => rpc("analytics_credits_grant_bonus", { p_app: app, p_owner: owner, p_amount: amount, p_note: note, p_key: key }),
  grantPurchase: (a) => rpc("analytics_credits_grant_purchase", {
    p_app: a.app, p_user: a.user, p_account: a.account, p_env: a.env, p_product: a.product, p_source_ref: a.ref, p_sub_txn: a.subTxn,
  }),
};

const deps: Deps = {
  credits,
  async serverApp(key) {
    const id = await rpc("analytics_verify_server_key", { p_key: key });
    if (!id) return null;
    const { data } = await db.from("analytics_apps").select("id,bundle_id,package_name,credits_enabled").eq("id", id).maybeSingle();
    return data ?? null;
  },
  async app(key) {
    const hit = appCache.get(key);
    if (hit && Date.now() - hit.at < 60_000) return hit.row;
    const { data } = await db.from("analytics_apps").select("id,bundle_id,package_name,credits_enabled").eq("app_key", key).maybeSingle();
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
      .select("product_id,kind,credits,analytics_product_entitlements(analytics_entitlements(key))")
      .eq("app_id", appId);
    if (e2) throw e2;
    const grants = new Map<string, Set<string>>();
    for (const p of prods ?? []) {
      const set = grants.get(p.product_id) ?? new Set<string>();
      for (const pe of (p as any).analytics_product_entitlements ?? []) if (pe.analytics_entitlements?.key) set.add(pe.analytics_entitlements.key);
      grants.set(p.product_id, set);
    }
    const info = new Map<string, { kind: string; credits: number }>();
    for (const p of prods ?? []) info.set((p as any).product_id, { kind: (p as any).kind, credits: Number((p as any).credits ?? 0) });
    const extra = (...ids: (string | null)[]) => {
      const hit = ids.map((id) => (id ? info.get(id) : undefined)).find((x) => x);
      return hit ? { ...(hit.credits > 0 ? { credits: hit.credits } : {}), ...(hit.kind === "consumable" ? { consumable: true } : {}) } : {};
    };
    const keysFor = (...ids: (string | null)[]) => [...new Set(ids.flatMap((id) => (id ? [...(grants.get(id) ?? [])] : [])))].sort();
    const all: Offering[] = (data ?? []).map((o: any) => ({
      key: o.key,
      packages: [...(o.analytics_packages ?? [])].sort((a: any, b: any) => a.position - b.position).map((p: any) => ({
        id: p.id, kind: p.kind, appleProductId: p.apple_product_id, googleProductId: p.google_product_id,
        entitlements: keysFor(p.apple_product_id, p.google_product_id),
        ...extra(p.apple_product_id, p.google_product_id),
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
