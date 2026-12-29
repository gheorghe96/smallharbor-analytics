/* eslint-disable @typescript-eslint/no-explicit-any */
// Smallharbor Purchases, the part that does not touch the store: backend calls, the on-device cache, the purchase
// flow and the stream of entitlement changes. The native store (StoreKit / Play Billing) is reached through an
// IapAdapter so all of this can be unit tested, and so the adapter for another IAP library is ~100 lines.

import type { KeyValueStorage, StoreContext } from "./core";

// ---------------------------------------------------------------- public types

export interface EntitlementInfo {
  active: boolean;
  /** Store product that grants it. */
  productId: string;
  /** When the paid period ends; null for lifetime. */
  expiresAt: Date | null;
  willRenew: boolean;
  isTrial: boolean;
}

export type Entitlements = Record<string, EntitlementInfo>;

export type PackageKind = "weekly" | "monthly" | "two_month" | "three_month" | "six_month" | "annual" | "lifetime" | "custom";

/** A store product as the native store reports it (live price, in the user's currency). */
export interface StoreProduct {
  /** Store product id (Android subscriptions: the product id, not "product:plan"). */
  id: string;
  title: string;
  /** Localised, ready to show, e.g. "$4.99". */
  displayPrice: string;
  /** Numeric price in `currency`, when the store gives it. */
  price?: number;
  currency?: string;
  /** Android subscriptions: the offer token of the chosen base plan's regular offer. */
  offerToken?: string;
  /** The library's own product object, untouched. */
  raw: unknown;
}

export interface Package {
  id: string;
  kind: PackageKind;
  /** Entitlement keys this package unlocks. */
  entitlements: string[];
  /** Store product id for this platform (Android subscriptions: "product:basePlan"). */
  productId: string;
  title: string;
  displayPrice: string;
  price?: number;
  currency?: string;
  /** Credits one purchase adds (a pack, or each paid period of a subscription); 0 when the package gives none. */
  credits: number;
  /** A credit pack: a one-time purchase that can be bought again and again. */
  consumable: boolean;
  /** @internal */
  _product: StoreProduct;
  /** @internal */
  _lifetime: boolean;
}

export interface Offering { key: string; packages: Package[] }

/** A user's credit wallet. Spent in this order: subscription, extra, bonus. */
export interface Credits {
  /** Credits from the active subscription. They end with it. */
  subscription: number;
  /** Credits from bought packs. They do not expire. */
  extra: number;
  /** Credits you gave (promotions, support). */
  bonus: number;
  total: number;
  /** When subscription credits end, if they do. */
  nextExpiry: Date | null;
}

export type Outcome =
  | {
    status: "success"; entitlements: Entitlements;
    /** The wallet after the purchase, when the app uses credits. */
    credits?: Credits;
    /** Credits this purchase added. 0 when they have not arrived yet (see `creditsPending`). */
    grantedCredits?: number;
    /** Paid, but the backend could not be reached: the credits are added the next time the app starts online. */
    creditsPending?: boolean;
  }
  | { status: "cancelled" }
  /** Waiting for approval (Ask to Buy, slow payment). The entitlement arrives through `subscribe`. */
  | { status: "pending" };

export type StoreErrorCode =
  | "not_configured" | "no_iap_library" | "no_offering" | "no_product" | "network" | "rejected" | "unverified" | "not_active" | "billing_unavailable";

export class StoreError extends Error {
  constructor(public code: StoreErrorCode, message?: string) { super(message ?? code); this.name = "StoreError"; }
}

// ---------------------------------------------------------------- adapter (the native store)

export interface StorePurchase {
  /** Store product id (Android: the sku). */
  productId: string;
  /** iOS: the signed transaction (JWS). Android: the purchase token. */
  token: string;
  /** Not paid yet (Ask to Buy, slow payment): never validated or finished. */
  pending: boolean;
  /** Unique id of this transaction/purchase, for de-duplication. */
  transactionId: string;
  /** Expiry the store reported, ms since epoch (used only for the short offline grant). */
  expiresAtMs?: number | null;
  raw: unknown;
}

export interface PurchaseFailure { cancelled: boolean; code: string; message: string }

export interface IapAdapter {
  platform: "ios" | "android";
  connect(): Promise<void>;
  getProducts(items: { productId: string; subscription: boolean; basePlanId?: string }[]): Promise<StoreProduct[]>;
  /** Starts the store's purchase sheet. The result arrives through onPurchase / onFailure. */
  buy(p: { product: StoreProduct; subscription: boolean; userId: string }): Promise<void>;
  onPurchase(cb: (p: StorePurchase) => void): () => void;
  onFailure(cb: (e: PurchaseFailure) => void): () => void;
  /** What the user owns right now, according to the store. */
  getOwned(): Promise<StorePurchase[]>;
  /** Asks the store to re-sync purchases (iOS: App Store sign-in prompt). */
  sync(): Promise<void>;
  /** Tells the store the purchase was delivered (iOS finish, Android acknowledge; a consumable is consumed so it can be bought again). */
  finish(p: StorePurchase, lifetime: boolean, consumable?: boolean): Promise<void>;
}

// ---------------------------------------------------------------- wire + cache

interface EntWire { active: boolean; productId: string; expiresAt: string | null; willRenew: boolean; isTrial: boolean }
interface OfferingsWire {
  current: { key: string; packages: PkgWire[] } | null;
  offerings: { key: string; packages: PkgWire[] }[];
}
interface PkgWire { id: string; kind: string; appleProductId: string | null; googleProductId: string | null; entitlements?: string[]; credits?: number; consumable?: boolean }
interface CreditsWire { subscription: number; extra: number; bonus: number; total: number; nextExpiry: string | null }
interface CreditsCache { userId: string; account: string | null; balance: CreditsWire }

interface Snapshot {
  userId: string; account: string | null;
  entitlements: Record<string, { active: boolean; productId: string; expiresAt: number | null; willRenew: boolean; isTrial: boolean }>;
  /** ms since epoch: the server's deadline for trusting this answer. */
  cacheUntil: number;
  /** store product id -> entitlement keys, learned from offerings, to work out what a purchase unlocks offline. */
  productEntitlements: Record<string, string[]>;
}

const K_SNAPSHOT = "@smallharbor/store/snapshot";
const K_OFFERINGS = "@smallharbor/store/offerings";
const K_CREDITS = "@smallharbor/store/credits";
/** An optimistic (offline) grant is trusted for at most this long. */
export const LOCAL_GRACE_MS = 24 * 3600 * 1000;
const KINDS = new Set(["weekly", "monthly", "two_month", "three_month", "six_month", "annual", "lifetime"]);

function parseTime(s: string | null | undefined): number | null {
  if (!s) return null;
  const t = Date.parse(s.replace(/(\.\d{3})\d+/, "$1"));
  return Number.isNaN(t) ? null : t;
}

function toCredits(w: CreditsWire): Credits {
  return { subscription: w.subscription, extra: w.extra, bonus: w.bonus, total: w.total, nextExpiry: w.nextExpiry ? new Date(parseTime(w.nextExpiry) ?? 0) : null };
}
const validBalance = (b: any): b is CreditsWire => !!b && ["subscription", "extra", "bonus", "total"].every((k) => typeof b[k] === "number");

function toPublic(snap: Snapshot): Entitlements {
  const out: Entitlements = {};
  for (const [k, v] of Object.entries(snap.entitlements)) {
    out[k] = { active: v.active, productId: v.productId, expiresAt: v.expiresAt == null ? null : new Date(v.expiresAt), willRenew: v.willRenew, isTrial: v.isTrial };
  }
  return out;
}

/** JWS payload (no signature check: only used to recognise Xcode's local StoreKit transactions in debug builds). */
export function decodeJwsPayload(jws: string): any | null {
  try {
    const part = jws.split(".")[1];
    if (!part) return null;
    const b64 = part.replace(/-/g, "+").replace(/_/g, "/");
    const json = typeof atob === "function" ? atob(b64) : (globalThis as any).Buffer?.from(b64, "base64").toString("binary");
    return JSON.parse(decodeURIComponent(Array.from(json as string, (c) => "%" + c.charCodeAt(0).toString(16).padStart(2, "0")).join("")));
  } catch { return null; }
}

// ---------------------------------------------------------------- engine

export interface EngineDeps {
  context: () => Promise<StoreContext | null>;
  identity: () => { userId: string | null; account: string | null };
  adapter: () => IapAdapter | null;
  track: (name: string, props?: Record<string, string | number | boolean | null>) => void;
  now?: () => number;
  log?: (...a: any[]) => void;
}

export class StoreEngine {
  private snapshot: Snapshot | null = null;
  private loaded = false;
  private listeners = new Set<(e: Entitlements) => void>();
  private started: Promise<void> | null = null;
  private retryTimer: ReturnType<typeof setTimeout> | null = null;
  private retryAttempt = 0;
  private readyListeners = new Set<() => void>();
  /** First reconnect delay after a failed start (doubles each time, capped at 60 s). Public so tests can shorten it. */
  retryBaseMs = 3000;
  private unsub: (() => void)[] = [];
  private inFlight: { pkg: Package; resolve: (o: Outcome) => void; reject: (e: unknown) => void } | null = null;
  private handling = new Set<string>();
  /** Debug builds only: Xcode StoreKit-file transactions are unlocked locally (the server cannot verify them). */
  private overlay: Record<string, Snapshot["entitlements"][string]> = {};
  private packages = new Map<string, Package>(); // package id -> package, from the last offerings()
  private wallet: CreditsCache | null = null;
  private walletLoaded = false;
  private creditListeners = new Set<(c: Credits | null) => void>();
  private consumables = new Set<string>(); // store product ids of credit packs, learned from offerings
  private now: () => number;
  private log: (...a: any[]) => void;

  constructor(private d: EngineDeps) {
    this.now = d.now ?? Date.now;
    this.log = d.log ?? (() => {});
  }

  // ---- reading (instant, offline)

  private usable(): Snapshot | null {
    const id = this.d.identity();
    const s = this.snapshot;
    if (!s || !id.userId) return null;
    return s.userId === id.userId && s.account === id.account && this.now() < s.cacheUntil ? s : null;
  }

  entitlements(): Entitlements { const s = this.usable(); return s ? toPublic(s) : {}; }

  isEntitled(key: string): boolean {
    const e = this.usable()?.entitlements[key];
    return !!e && e.active && (e.expiresAt == null || e.expiresAt > this.now());
  }

  subscribe(cb: (e: Entitlements) => void): () => void {
    this.listeners.add(cb);
    try { cb(this.entitlements()); } catch { /* listener errors never break the SDK */ }
    return () => { this.listeners.delete(cb); };
  }

  private emit() {
    const e = this.entitlements();
    for (const cb of Array.from(this.listeners)) { try { cb(e); } catch { /* ignore */ } }
  }

  // ---- credits (wallet)

  private walletNow(): CreditsCache | null {
    const id = this.d.identity();
    const w = this.wallet;
    return w && id.userId && w.userId === id.userId && w.account === id.account ? w : null;
  }

  /** The last known balance, instantly and offline. Null when the app has no credits or none has been fetched yet. */
  cachedCredits(): Credits | null { const w = this.walletNow(); return w ? toCredits(w.balance) : null; }

  /**
   * Whether the last known balance covers `cost`. Instant, for enabling or disabling a button. It is advisory: your
   * backend must still spend the credits (spending is checked there, never in the app).
   */
  canAfford(cost: number): boolean {
    const w = this.walletNow();
    return !!w && Number.isFinite(cost) && cost >= 0 && w.balance.total >= cost;
  }

  /** Calls back now and whenever the balance changes (a purchase, a refresh). Receives null while there is none. */
  subscribeCredits(cb: (c: Credits | null) => void): () => void {
    this.creditListeners.add(cb);
    try { cb(this.cachedCredits()); } catch { /* ignore */ }
    return () => { this.creditListeners.delete(cb); };
  }

  private emitCredits() {
    const c = this.cachedCredits();
    for (const cb of Array.from(this.creditListeners)) { try { cb(c); } catch { /* ignore */ } }
  }

  private async setWallet(balance: CreditsWire | null, ctx: StoreContext) {
    const id = this.d.identity();
    if (id.userId !== ctx.userId || id.account !== ctx.account) return;   // the user changed while the answer was in flight
    this.wallet = balance ? { userId: ctx.userId, account: ctx.account, balance } : null;
    try {
      if (this.wallet) await ctx.storage.setItem(K_CREDITS, JSON.stringify(this.wallet));
      else await ctx.storage.removeItem?.(K_CREDITS);
    } catch { /* ignore */ }
    this.emitCredits();
  }

  /**
   * Fetches the wallet from the backend. Returns null when the app does not use credits. Offline it returns the last
   * known balance instead of failing.
   */
  async credits(): Promise<Credits | null> {
    const ctx = await this.ctx();
    await this.load(ctx.storage);
    try {
      const data = await this.post("credits", {}, ctx);
      if (!data?.enabled || !validBalance(data.credits)) { await this.setWallet(null, ctx); return null; }
      await this.setWallet(data.credits, ctx);
      return this.cachedCredits();
    } catch (e) {
      if (e instanceof StoreError && e.code === "network") return this.cachedCredits();
      throw e;
    }
  }

  // ---- storage

  private async ctx(): Promise<StoreContext> {
    const c = await this.d.context();
    if (!c) throw new StoreError("not_configured", "Call init() from @smallharbor/analytics first");
    return c;
  }

  private async load(storage: KeyValueStorage) {
    if (this.loaded) return;
    this.loaded = true;
    try { const raw = await storage.getItem(K_SNAPSHOT); if (raw) this.snapshot = JSON.parse(raw); } catch { /* start empty */ }
    if (!this.walletLoaded) {
      this.walletLoaded = true;
      try { const raw = await storage.getItem(K_CREDITS); if (raw) this.wallet = JSON.parse(raw); } catch { /* none */ }
    }
  }

  private async persist(storage: KeyValueStorage) {
    try { await storage.setItem(K_SNAPSHOT, JSON.stringify(this.snapshot)); } catch { /* ignore */ }
  }

  // ---- backend

  private async post(route: string, body: Record<string, unknown>, ctx: StoreContext): Promise<any> {
    const payload: Record<string, unknown> = {
      ...body, appKey: ctx.appKey, appUserId: ctx.userId, environment: ctx.debug ? "debug" : "release",
      ...(ctx.account ? { accountId: ctx.account } : {}),
    };
    let status = 0; let data: any = null;
    try {
      const ctrl = typeof AbortController !== "undefined" ? new AbortController() : null;
      const to = setTimeout(() => ctrl?.abort(), 15000);
      try {
        const res = await ctx.fetch(`${ctx.baseUrl}/${route}`, {
          method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(payload), signal: ctrl?.signal,
        });
        status = res.status;
        data = await res.json().catch(() => null);
      } finally { clearTimeout(to); }
    } catch { status = 0; }
    if (status >= 200 && status < 300) return data;
    if (status === 0 || status >= 500 || status === 429 || status === 408) throw new StoreError("network");
    throw new StoreError("rejected", data?.error ?? `http_${status}`);
  }

  /** Takes a server answer for this user into the cache and tells listeners. */
  private async accept(data: any, ctx: StoreContext): Promise<Entitlements> {
    if (!data || typeof data.entitlements !== "object" || data.entitlements === null) throw new StoreError("network");
    // The server answers for the user in the request: ignore it if the user changed while it was in flight.
    const id = this.d.identity();
    if (id.userId !== ctx.userId || id.account !== ctx.account) return {};
    const ents: Snapshot["entitlements"] = {};
    for (const [k, v] of Object.entries<EntWire>(data.entitlements)) {
      ents[k] = { active: !!v.active, productId: v.productId, expiresAt: parseTime(v.expiresAt), willRenew: !!v.willRenew, isTrial: !!v.isTrial };
    }
    for (const [k, v] of Object.entries(this.overlay)) if (!ents[k] && (v.expiresAt == null || v.expiresAt > this.now())) ents[k] = v;
    const cacheUntil = parseTime(data.cacheUntil) ?? this.now();
    this.snapshot = { userId: ctx.userId, account: ctx.account, entitlements: ents, cacheUntil, productEntitlements: this.snapshot?.productEntitlements ?? {} };
    await this.persist(ctx.storage);
    this.emit();
    return this.entitlements();
  }

  private learn(map: Record<string, string[]>, ctx: StoreContext) {
    if (Object.keys(map).length === 0) return;
    if (!this.snapshot) {
      this.snapshot = { userId: ctx.userId, account: ctx.account, entitlements: {}, cacheUntil: this.now(), productEntitlements: map };
    } else {
      this.snapshot.productEntitlements = { ...this.snapshot.productEntitlements, ...map };
    }
    void this.persist(ctx.storage);
  }

  /** Offline / server unreachable: the store already confirmed the payment, so unlock what the product grants for a while. */
  private grantLocally(productId: string, expiresAtMs: number | null | undefined, ctx: StoreContext, extraKeys: string[] = []): Entitlements {
    const keys = Array.from(new Set([...(this.snapshot?.productEntitlements[productId] ?? []), ...extraKeys]));
    const mine = this.snapshot && this.snapshot.userId === ctx.userId ? this.snapshot.entitlements : {};
    const ents = { ...mine };
    for (const k of keys) ents[k] = { active: true, productId, expiresAt: expiresAtMs ?? null, willRenew: true, isTrial: false };
    const until = Math.min(expiresAtMs ?? Number.MAX_SAFE_INTEGER, this.now() + LOCAL_GRACE_MS);
    this.snapshot = { userId: ctx.userId, account: ctx.account, entitlements: ents, cacheUntil: until, productEntitlements: this.snapshot?.productEntitlements ?? {} };
    void this.persist(ctx.storage);
    this.emit();
    return this.entitlements();
  }

  // ---- lifecycle

  /** Loads the cache, connects to the store, and starts watching for purchases (renewals, restores, deferred approvals). */
  start(): Promise<void> {
    if (!this.started) {
      this.started = this.doStart().catch((e) => {
        this.started = null;
        // No connection to the store (offline, Play Billing not ready): keep trying in the background. A missing library never fixes itself.
        if (!(e instanceof StoreError) || e.code !== "no_iap_library") this.scheduleRetry();
        throw e;
      });
    }
    return this.started;
  }

  private scheduleRetry() {
    if (this.retryTimer || this.retryAttempt >= 8) return;
    const delay = Math.min(this.retryBaseMs * 2 ** this.retryAttempt, 60_000);
    this.retryAttempt++;
    this.retryTimer = setTimeout(() => { this.retryTimer = null; void this.start().catch(() => {}); }, delay);
    (this.retryTimer as any)?.unref?.();
  }

  /** Reconnect now if the store is not connected (call when the app returns to the foreground). Starts the backoff over. */
  retryNow() {
    if (this.started) return;
    if (this.retryTimer) { clearTimeout(this.retryTimer); this.retryTimer = null; }
    this.retryAttempt = 0;
    void this.start().catch(() => {});
  }

  /** Calls back each time the store connection is (re)established, e.g. to reload offerings after being offline. */
  onReady(cb: () => void): () => void {
    this.readyListeners.add(cb);
    return () => { this.readyListeners.delete(cb); };
  }

  private async doStart() {
    const ctx = await this.ctx();
    await this.load(ctx.storage);
    this.emit();
    const a = this.d.adapter();
    if (!a) throw new StoreError("no_iap_library", "Install expo-iap (npx expo install expo-iap) to make purchases");
    await a.connect().catch((e) => { throw new StoreError("billing_unavailable", String(e?.message ?? e)); });
    this.unsub.push(a.onPurchase((p) => { void this.onPurchase(p); }));
    this.unsub.push(a.onFailure((f) => this.onFailure(f)));
    // Learn what each product unlocks (works offline from the cache), then re-validate what the user owns.
    void this.offerings().catch(() => {});
    void this.validateOwned().catch((e) => this.log("validateOwned", String(e)));
    void this.refresh().catch(() => {});
    this.retryAttempt = 0;
    for (const cb of [...this.readyListeners]) { try { cb(); } catch { /* a listener must not break the store */ } }
  }

  stop() {
    this.unsub.forEach((u) => u()); this.unsub = []; this.started = null; this.inFlight = null;
    if (this.retryTimer) { clearTimeout(this.retryTimer); this.retryTimer = null; }
    this.retryAttempt = 0;
  }

  // ---- offerings

  async offerings(): Promise<Offering | null> {
    const ctx = await this.ctx();
    await this.load(ctx.storage);
    const a = this.d.adapter();
    if (!a) throw new StoreError("no_iap_library", "Install expo-iap (npx expo install expo-iap) to make purchases");
    await this.start();   // reconnects if an earlier start failed (offline); no-op when already connected
    let wire: OfferingsWire | null = null;
    try {
      wire = await this.post("offerings", {}, ctx);
      await ctx.storage.setItem(K_OFFERINGS, JSON.stringify(wire)).catch(() => {});
    } catch (e) {
      if (!(e instanceof StoreError) || e.code !== "network") throw e;
      try { const raw = await ctx.storage.getItem(K_OFFERINGS); if (raw) wire = JSON.parse(raw); } catch { /* none */ }
      if (!wire) throw e;
    }
    const cur = wire?.current;
    if (!cur) return null;

    const map: Record<string, string[]> = {};
    for (const p of cur.packages) {
      const ents = p.entitlements ?? [];
      for (const id of [p.appleProductId, p.googleProductId]) if (id) map[id] = ents;
      if (p.googleProductId?.includes(":")) map[p.googleProductId.split(":")[0]] = ents;
    }
    this.learn(map, ctx);

    const wanted = cur.packages
      .map((p) => ({ p, store: a.platform === "ios" ? p.appleProductId : p.googleProductId }))
      .filter((x): x is { p: PkgWire; store: string } => !!x.store);
    const items = wanted.map(({ p, store }) => {
      const [productId, basePlanId] = a.platform === "android" ? store.split(":") : [store, undefined];
      return { productId, subscription: p.kind !== "lifetime" && !p.consumable, basePlanId: basePlanId || undefined };
    });
    const products = await a.getProducts(items);
    const out: Package[] = [];
    for (let i = 0; i < wanted.length; i++) {
      const { p, store } = wanted[i];
      const it = items[i];
      const pr = products.find((x) => x.id === it.productId);
      if (!pr) { this.log("product missing in store", store); continue; }
      const kind = (KINDS.has(p.kind) ? p.kind : "custom") as PackageKind;
      const pkg: Package = {
        id: p.id, kind, entitlements: p.entitlements ?? [], productId: store, title: pr.title,
        displayPrice: pr.displayPrice, price: pr.price, currency: pr.currency, _product: pr, _lifetime: kind === "lifetime",
        credits: Number(p.credits ?? 0) || 0, consumable: p.consumable === true,
      };
      if (pkg.consumable) this.consumables.add(it.productId);
      out.push(pkg);
      this.packages.set(pkg.id, pkg);
    }
    return { key: cur.key, packages: out };
  }

  // ---- purchase

  async purchase(pkg: Package): Promise<Outcome> {
    const ctx = await this.ctx();
    const a = this.d.adapter();
    if (!a) throw new StoreError("no_iap_library", "Install expo-iap (npx expo install expo-iap) to make purchases");
    await this.start();
    if (this.inFlight) throw new StoreError("rejected", "another_purchase_in_progress");
    const props = { productId: pkg.productId, package: pkg.kind };
    this.d.track("purchase_started", props);

    const done = new Promise<Outcome>((resolve, reject) => { this.inFlight = { pkg, resolve, reject }; });
    done.catch(() => {}); // the caller awaits it; this just avoids an unhandled-rejection warning on early throws
    try {
      await a.buy({ product: pkg._product, subscription: !pkg._lifetime, userId: ctx.userId });
    } catch (e: any) {
      this.inFlight = null;
      const cancelled = /cancel/i.test(String(e?.code ?? e?.message ?? ""));
      if (cancelled) { this.d.track("purchase_cancelled", props); return { status: "cancelled" }; }
      this.d.track("purchase_failed", { ...props, reason: "store_error" });
      throw new StoreError("billing_unavailable", String(e?.message ?? e));
    }
    try { return await done; } finally { this.inFlight = null; }
  }

  private onFailure(f: PurchaseFailure) {
    const w = this.inFlight;
    if (!w) return;
    const props = { productId: w.pkg.productId, package: w.pkg.kind };
    if (f.cancelled) { this.d.track("purchase_cancelled", props); w.resolve({ status: "cancelled" }); }
    else { this.d.track("purchase_failed", { ...props, reason: f.code }); w.reject(new StoreError("billing_unavailable", f.message)); }
  }

  /** A purchase the store reports: ours (in flight), or a renewal / restored / approved-later one. */
  private async onPurchase(p: StorePurchase) {
    const waiting = this.inFlight;
    const mine = waiting && this.matches(waiting.pkg, p.productId) ? waiting : null;
    if (p.pending) { mine?.resolve({ status: "pending" }); return; }
    if (this.handling.has(p.transactionId)) return;
    this.handling.add(p.transactionId);
    try {
      const res = await this.validateAndFinish(p, mine?.pkg._lifetime ?? this.isLifetime(p.productId));
      const ents = res.ents;
      if (mine) {
        const need = mine.pkg.entitlements;
        if (need.length > 0 && !need.some((k) => ents[k]?.active)) {
          // The store handed back an old, expired transaction: do not report a purchase that unlocked nothing.
          this.d.track("purchase_failed", { productId: mine.pkg.productId, package: mine.pkg.kind, reason: "not_active" });
          mine.reject(new StoreError("not_active", "The purchase did not unlock anything (an expired transaction came back)"));
        } else {
          this.d.track("purchase_completed", { productId: mine.pkg.productId, package: mine.pkg.kind });
          const wallet = this.cachedCredits();
          mine.resolve({
            status: "success", entitlements: ents,
            ...(wallet ? { credits: wallet } : {}),
            ...(res.granted !== undefined ? { grantedCredits: res.granted } : {}),
            ...(res.creditsPending ? { creditsPending: true } : {}),
          });
        }
      }
    } catch (e) {
      mine?.reject(e);
      this.log("purchase handling failed", String(e));
    } finally { this.handling.delete(p.transactionId); }
  }

  private matches(pkg: Package, storeProductId: string): boolean {
    return pkg.productId === storeProductId || pkg.productId.split(":")[0] === storeProductId;
  }

  private isLifetime(storeProductId: string): boolean {
    for (const pkg of this.packages.values()) if (pkg._lifetime && this.matches(pkg, storeProductId)) return true;
    return false;
  }

  /** Sends one purchase to the server and only then tells the store it was delivered. */
  private async validateAndFinish(p: StorePurchase, lifetime: boolean): Promise<{ ents: Entitlements; granted?: number; creditsPending?: boolean }> {
    const ctx = await this.ctx();
    const a = this.d.adapter()!;
    let ents: Entitlements;
    let consumable = this.consumables.has(p.productId);
    let granted: number | undefined;
    try {
      const body = a.platform === "ios"
        ? { signedTransaction: p.token }
        : { purchaseToken: p.token, productId: p.productId, ...(lifetime ? { productType: "inapp" } : {}) };
      const data = await this.post("validate", body, ctx);
      ents = await this.accept(data, ctx);
      if (data?.consumable === true) consumable = true;
      if (validBalance(data?.credits)) await this.setWallet(data.credits, ctx);
      if (typeof data?.grantedCredits === "number") granted = data.grantedCredits;
      if (data?.pending) return { ents, granted }; // the store says it is not paid yet: do not finish
    } catch (e) {
      if (e instanceof StoreError && e.code === "network") {
        // Paid, confirmed by the store, but the backend is unreachable: unlock now, leave it unfinished so it is
        // re-validated on the next launch. Credits only ever come from the server, so a pack stays unfinished and
        // adds its credits then (the server counts each transaction once).
        if (consumable) return { ents: this.entitlements(), granted: 0, creditsPending: true };
        return { ents: this.grantLocally(p.productId, p.expiresAtMs, ctx) };
      }
      if (e instanceof StoreError && e.code === "rejected" && e.message === "invalid_signature" && ctx.debug && a.platform === "ios"
          && decodeJwsPayload(p.token)?.environment === "Xcode") {
        // Xcode's local StoreKit file is signed by Xcode, not Apple: debug builds only, never validated.
        this.log("Xcode local transaction accepted without validation (debug only)");
        const keys = this.snapshot?.productEntitlements[p.productId] ?? [];
        const info = { active: true, productId: p.productId, expiresAt: p.expiresAtMs ?? null, willRenew: true, isTrial: false };
        for (const k of keys) this.overlay[k] = info;
        await a.finish(p, lifetime).catch(() => {});
        return { ents: this.grantLocally(p.productId, p.expiresAtMs, ctx) };
      }
      throw e;
    }
    // Only now, with the server's answer in hand: a pack is consumed so it can be bought again.
    await a.finish(p, lifetime, consumable).catch((e) => this.log("finish failed", String(e)));
    return { ents, granted };
  }

  /** Validates everything the store says the user owns (new phone, reinstall, renewals while the app was closed). */
  private async validateOwned() {
    const a = this.d.adapter();
    if (!a) return;
    for (const p of await a.getOwned()) {
      if (p.pending || this.handling.has(p.transactionId)) continue;
      this.handling.add(p.transactionId);
      try { await this.validateAndFinish(p, this.isLifetime(p.productId)); }
      catch (e) { this.log("validate owned failed", p.productId, String(e)); }
      finally { this.handling.delete(p.transactionId); }
    }
  }

  // ---- other public operations

  /** Re-syncs with the store and re-validates what the user owns (new phone, reinstall). */
  async restore(): Promise<Entitlements> {
    const a = this.d.adapter();
    if (!a) throw new StoreError("no_iap_library", "Install expo-iap (npx expo install expo-iap) to make purchases");
    await this.start();
    await a.sync().catch(() => {});
    await this.validateOwned();
    return this.refresh();
  }

  /** Asks the backend for the current entitlements. If it is unreachable the cached answer keeps serving until its deadline. */
  async refresh(): Promise<Entitlements> {
    const ctx = await this.ctx();
    await this.load(ctx.storage);
    return this.accept(await this.post("entitlements", {}, ctx), ctx);
  }

  /** Links this device to your own account id, so purchases follow the account across devices. */
  async logIn(accountId: string, link: (id: string) => void): Promise<void> {
    const before = await this.ctx();
    await this.load(before.storage);
    link(accountId);
    const ctx = await this.ctx();
    const data = await this.post("login", {}, ctx);
    await this.accept(data, ctx);
    // The account's wallet may differ from the device's: show the right one (only for apps that use credits).
    if (this.wallet) void this.credits().catch(() => {});
    else this.emitCredits();
  }

  /** Forgets the cached entitlements (the caller resets the analytics identity). */
  async clear(): Promise<void> {
    const c = await this.d.context();
    this.overlay = {};
    // What each product unlocks is about the app, not the user: keep it so an offline purchase right after logOut still unlocks.
    const learned = this.snapshot?.productEntitlements ?? {};
    this.snapshot = { userId: "", account: null, entitlements: {}, cacheUntil: 0, productEntitlements: learned };
    if (c) await c.storage.setItem(K_SNAPSHOT, JSON.stringify(this.snapshot)).catch(() => {});
    this.wallet = null;
    if (c) await c.storage.removeItem(K_CREDITS).catch(() => {});
    this.emit();
    this.emitCredits();
  }
}
