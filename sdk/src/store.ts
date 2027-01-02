/* eslint-disable @typescript-eslint/no-explicit-any */
declare const require: any;

import { _identity, _log, _storeContext, identify, reset, track } from "./core";
import { StoreEngine } from "./store-core";
import { buildSubscriptions } from "./plans";
import type { Subscriptions } from "./plans";
import type { IapAdapter, Offering, Outcome, Entitlements, Credits, PurchaseFailure, StoreProduct, StorePurchase } from "./store-core";

export { StoreError } from "./store-core";
export { buildSubscriptions } from "./plans";
export type { Plan, PlanPeriod, Subscriptions } from "./plans";
export type { Entitlements, EntitlementInfo, Credits, Offering, Outcome, Package, PackageKind, StoreErrorCode, StoreProduct } from "./store-core";

// Metro only resolves require("literal") calls that sit directly inside a try block (optional dependencies).
let RN: any = null;
try { RN = require("react-native"); } catch { /* tests */ }
let ExpoIap: any = null;
try { ExpoIap = require("expo-iap"); } catch { /* optional: purchases need it */ }

/** Adapter for expo-iap (StoreKit 2 + Play Billing). */
export function expoIapAdapter(iap: any, os: "ios" | "android"): IapAdapter {
  const toPurchase = (p: any): StorePurchase => ({
    productId: String(p.productId),
    token: String(p.purchaseToken ?? ""),
    pending: p.purchaseState === "pending",
    transactionId: String(p.transactionId ?? p.id ?? p.purchaseToken ?? p.productId),
    expiresAtMs: typeof p.expirationDateIOS === "number" ? p.expirationDateIOS : null,
    raw: p,
  });
  return {
    platform: os,
    async connect() { await iap.initConnection(); },
    async getProducts(items) {
      const out: StoreProduct[] = [];
      const subs = items.filter((i) => i.subscription);
      const ones = items.filter((i) => !i.subscription);
      const map = (p: any, offerToken?: string): StoreProduct => ({
        id: String(p.id), title: p.displayName || p.title || String(p.id), displayPrice: String(p.displayPrice ?? ""),
        price: typeof p.price === "number" ? p.price : undefined, currency: p.currency ?? undefined, offerToken, raw: p,
      });
      if (subs.length) {
        const res: any[] = (await iap.fetchProducts({ skus: Array.from(new Set(subs.map((s) => s.productId))), type: "subs" })) ?? [];
        for (const p of res) {
          const wanted = subs.filter((s) => s.productId === p.id);
          if (os === "android") {
            for (const w of wanted) {
              // The regular offer of the base plan: the one with no offer id (promotions have one).
              const offers: any[] = p.subscriptionOffers ?? [];
              const o = offers.find((x) => x.basePlanIdAndroid === w.basePlanId && !x.id) ?? offers.find((x) => x.basePlanIdAndroid === w.basePlanId);
              if (o?.offerTokenAndroid) out.push({ ...map(p, o.offerTokenAndroid), displayPrice: o.displayPrice ?? p.displayPrice, price: p.price ?? undefined });
            }
          } else out.push(map(p));
        }
      }
      if (ones.length) {
        const res: any[] = (await iap.fetchProducts({ skus: ones.map((s) => s.productId), type: "in-app" })) ?? [];
        for (const p of res) out.push(map(p));
      }
      return out;
    },
    async buy({ product, subscription, userId }) {
      const type = subscription ? "subs" : "in-app";
      const request: any = os === "ios"
        ? { apple: { sku: product.id, appAccountToken: userId } }
        : { google: { skus: [product.id], obfuscatedAccountId: userId, ...(subscription && product.offerToken ? { subscriptionOffers: [{ sku: product.id, offerToken: product.offerToken }] } : {}) } };
      await iap.requestPurchase({ type, request });
    },
    onPurchase(cb) {
      const sub = iap.purchaseUpdatedListener((p: any) => cb(toPurchase(p)));
      return () => sub?.remove?.();
    },
    onFailure(cb) {
      const sub = iap.purchaseErrorListener((e: any) => {
        const f: PurchaseFailure = { cancelled: e?.code === "user-cancelled" || /cancel/i.test(String(e?.code)), code: String(e?.code ?? "error"), message: String(e?.message ?? "purchase failed") };
        cb(f);
      });
      return () => sub?.remove?.();
    },
    async getOwned() { return ((await iap.getAvailablePurchases()) ?? []).map(toPurchase).filter((p: StorePurchase) => p.token); },
    async sync() { await iap.restorePurchases(); },
    async finish(p, lifetime, consumable) { await iap.finishTransaction({ purchase: p.raw, isConsumable: consumable === true }); void lifetime; },
  };
}

let adapterOverride: IapAdapter | null = null;
function adapter(): IapAdapter | null {
  if (adapterOverride) return adapterOverride;
  const os = RN?.Platform?.OS;
  if (!ExpoIap || (os !== "ios" && os !== "android")) return null;
  return expoIapAdapter(ExpoIap, os);
}

const engine = new StoreEngine({
  context: _storeContext, identity: _identity, adapter, track, log: _log,
});

/**
 * Smallharbor Purchases: offerings, purchases and "is this user pro?".
 * Call `init()` from the analytics SDK first, then `Store.start()`.
 */
export const Store = {
  /** Connects to the store and keeps entitlements fresh (renewals, restores, deferred approvals). Call once at launch. */
  start: (): Promise<void> => engine.start(),
  /** The current offering with live store prices, or null if none is set current in the dashboard. */
  offerings: (): Promise<Offering | null> => engine.offerings(),
  /**
   * Everything a paywall needs, already processed: the plans of the current offering with localised prices, price per
   * month, savings against the dearest plan, a best-value flag, and which plan the user owns (with expiry, renewal and
   * trial state). Call `Store.purchase(plan.package)` to buy one. Empty `plans` when no offering is current.
   */
  subscriptions: async (): Promise<Subscriptions> => buildSubscriptions(await engine.offerings(), engine.entitlements()),
  /** Starts a purchase. Resolves `success` only when the package's entitlement is really active. */
  purchase: (pkg: Offering["packages"][number]): Promise<Outcome> => engine.purchase(pkg),
  /** Re-syncs with the store and re-validates what the user owns (new phone, reinstall). */
  restore: (): Promise<Entitlements> => engine.restore(),
  /** Asks the backend for the current entitlements. */
  refresh: (): Promise<Entitlements> => engine.refresh(),
  /** Links this device to your own account id, so purchases follow the account across devices. */
  logIn: (accountId: string): Promise<void> => engine.logIn(accountId, (id) => identify(id)),
  /** Forgets the account and starts a fresh anonymous user (also resets analytics identity). */
  logOut: async (): Promise<void> => { await engine.clear(); await reset(); },
  /** Whether the user has this entitlement right now. Instant and offline-safe: answers from the cache. */
  isEntitled: (key: string): boolean => engine.isEntitled(key),
  entitlements: (): Entitlements => engine.entitlements(),
  /** Calls back each time the store connection is (re)established, so a paywall that opened offline can reload its offerings. */
  onReady: (cb: () => void): (() => void) => engine.onReady(cb),
  /**
   * The user's credit wallet from the backend, or null when this app does not use credits. Offline it returns the
   * last known balance. Credits are optional: apps with only subscriptions never call this.
   */
  credits: (): Promise<Credits | null> => engine.credits(),
  /** The last known wallet, instantly and offline (null until `credits()` or a purchase has fetched it). */
  cachedCredits: (): Credits | null => engine.cachedCredits(),
  /**
   * Whether the last known balance covers `cost`: for showing or disabling a "Generate" button. Advisory only: the
   * real check and charge happen on your backend with a server key, never in the app.
   */
  canAfford: (cost: number): boolean => engine.canAfford(cost),
  /** Calls back now and on every balance change (purchases, `credits()`). Returns the unsubscribe function. */
  subscribeCredits: (cb: (c: Credits | null) => void): (() => void) => engine.subscribeCredits(cb),
  /** Calls back now and on every change. Returns the unsubscribe function. */
  subscribe: (cb: (e: Entitlements) => void): (() => void) => engine.subscribe(cb),
};

/** @internal tests */
export const _store = { engine, setAdapter(a: IapAdapter | null) { adapterOverride = a; engine.stop(); } };

// Back in the foreground after being offline: reconnect to the store right away instead of waiting for the next backoff.
RN?.AppState?.addEventListener?.("change", (st: string) => { if (st === "active") engine.retryNow(); });
