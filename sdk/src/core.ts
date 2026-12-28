/* eslint-disable @typescript-eslint/no-explicit-any */
declare const require: any;
declare const __DEV__: boolean | undefined;

export interface KeyValueStorage {
  getItem(key: string): Promise<string | null>;
  setItem(key: string, value: string): Promise<void>;
  removeItem(key: string): Promise<void>;
}

export interface InitOptions {
  /** Public app key from the dashboard (shk_...). */
  appKey: string;
  /** Ingest URL, e.g. https://<project>.supabase.co/functions/v1/ingest */
  endpoint: string;
  /** App version. If omitted, tries expo-application. */
  appVersion?: string;
  /** Seconds between automatic flushes. Default 15. */
  flushIntervalSec?: number;
  /** Events per request that trigger an immediate flush. Default 20. */
  batchSize?: number;
  /** Background time after which a new session starts. Default 30 min. */
  sessionTimeoutMs?: number;
  /** Track foreground/background automatically. Default true. */
  autoTrackSessions?: boolean;
  /** Start disabled (e.g. until consent). Call optIn() later. */
  startOptedOut?: boolean;
  /**
   * true = this is a debug/development build: its users and events are tagged "debug" and
   * shown under the Debug switch in the dashboard. Defaults to React Native's __DEV__
   * (true in dev builds, false in release builds).
   */
  debug?: boolean;
  /** Log SDK activity to the console. Default false. */
  verbose?: boolean;
  /** Override persistent storage (defaults to AsyncStorage, falls back to memory). */
  storage?: KeyValueStorage;
  /** Override fetch (tests). */
  fetch?: typeof fetch;
}

type Props = Record<string, string | number | boolean | null>;
interface QueuedEvent { name: string; screen?: string; sessionId?: string; props?: Props; ts: string }

const K_USER = "@smallharbor/user";
const K_QUEUE = "@smallharbor/queue";
const K_OPTOUT = "@smallharbor/optout";
const K_USERPROPS = "@smallharbor/userprops";
const K_EXTERNAL = "@smallharbor/external";
const MAX_QUEUE = 1000;
const MAX_BATCH = 100;

let cfg: Required<Pick<InitOptions, "appKey" | "endpoint" | "flushIntervalSec" | "batchSize" | "sessionTimeoutMs">> & {
  appVersion?: string; fetch: typeof fetch; verbose: boolean; environment: "debug" | "release";
} | null = null;
let storage: KeyValueStorage;
let userId: string | null = null;
let userProps: Props = {};
let externalId: string | null = null;
let queue: QueuedEvent[] = [];
let optedOut = false;
let sessionId: string | null = null;
let currentScreen: string | undefined;
let lastActiveAt = 0;
let flushing = false;
let backoffUntil = 0;
let persistTimer: any = null;
let readyPromise: Promise<void> = Promise.resolve();
let started = false;
let timer: any = null;
let appStateSub: { remove(): void } | null = null;

const log = (...a: any[]) => { if (cfg?.verbose) console.log("[smallharbor]", ...a); };

function uuid(): string {
  const c: any = (globalThis as any).crypto;
  if (c?.randomUUID) return c.randomUUID();
  const b = new Uint8Array(16);
  if (c?.getRandomValues) c.getRandomValues(b); else for (let i = 0; i < 16; i++) b[i] = Math.floor(Math.random() * 256);
  b[6] = (b[6] & 0x0f) | 0x40; b[8] = (b[8] & 0x3f) | 0x80;
  const h = Array.from(b, (x) => x.toString(16).padStart(2, "0")).join("");
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`;
}

function memoryStorage(): KeyValueStorage {
  const m = new Map<string, string>();
  return {
    getItem: async (k) => m.get(k) ?? null,
    setItem: async (k, v) => { m.set(k, v); },
    removeItem: async (k) => { m.delete(k); },
  };
}

// Metro only resolves require("literal") calls that sit directly inside a try block
// (optional dependencies), so every optional module is loaded exactly like this.
let RN: any = null;
try { RN = require("react-native"); } catch { /* not in React Native (tests) */ }
let AsyncStorageMod: any = null;
try { AsyncStorageMod = require("@react-native-async-storage/async-storage"); } catch { /* optional */ }
let ExpoApplication: any = null;
try { ExpoApplication = require("expo-application"); } catch { /* optional */ }
let ExpoDevice: any = null;
try { ExpoDevice = require("expo-device"); } catch { /* optional */ }

function defaultStorage(): KeyValueStorage {
  const as = AsyncStorageMod?.default ?? AsyncStorageMod;
  if (as?.getItem) return as;
  console.warn("[smallharbor] AsyncStorage not found: install @react-native-async-storage/async-storage so the user ID survives restarts.");
  return memoryStorage();
}

function deviceInfo() {
  const rn = RN;
  const app = ExpoApplication;
  const dev = ExpoDevice;
  let locale: string | undefined;
  try { locale = Intl.DateTimeFormat().resolvedOptions().locale; } catch { /* ignore */ }
  return {
    platform: rn?.Platform?.OS as string | undefined,
    osVersion: rn?.Platform?.Version != null ? String(rn.Platform.Version) : undefined,
    appVersion: cfg?.appVersion ?? (app?.nativeApplicationVersion as string | undefined),
    deviceModel: dev?.modelName as string | undefined,
    locale,
  };
}

function schedulePersist() {
  if (persistTimer) return;
  persistTimer = setTimeout(async () => {
    persistTimer = null;
    try { await storage.setItem(K_QUEUE, JSON.stringify(queue)); } catch { /* ignore */ }
  }, 800);
}

function enqueue(e: QueuedEvent) {
  if (optedOut) return;
  queue.push(e);
  if (queue.length > MAX_QUEUE) queue.splice(0, queue.length - MAX_QUEUE);
  schedulePersist();
  if (cfg && queue.length >= cfg.batchSize) void flush();
}

function newSession() {
  sessionId = uuid();
  enqueue({ name: "session_start", sessionId, ts: new Date().toISOString() });
}

/** Initialise once, as early as possible (e.g. in your root layout). */
export function init(options: InitOptions): void {
  if (started) return;
  if (!/^shk_[0-9a-f]{32}$/.test(options.appKey)) console.warn("[smallharbor] appKey looks invalid");
  started = true;
  cfg = {
    appKey: options.appKey,
    endpoint: options.endpoint,
    flushIntervalSec: options.flushIntervalSec ?? 15,
    batchSize: Math.min(options.batchSize ?? 20, MAX_BATCH),
    sessionTimeoutMs: options.sessionTimeoutMs ?? 30 * 60 * 1000,
    verbose: options.verbose ?? false,
    environment: (options.debug ?? (typeof __DEV__ !== "undefined" ? __DEV__ : false)) ? "debug" : "release",
    appVersion: options.appVersion,
    fetch: options.fetch ?? (globalThis.fetch as typeof fetch),
  };
  storage = options.storage ?? defaultStorage();
  const preQueue = queue; // events tracked before init finished
  queue = [];

  readyPromise = (async () => {
    let firstOpen = false;
    try {
      const raw = await storage.getItem(K_USER);
      if (raw) userId = JSON.parse(raw).id;
    } catch { /* ignore */ }
    if (!userId) {
      userId = uuid();
      firstOpen = true;
      try { await storage.setItem(K_USER, JSON.stringify({ id: userId, createdAt: new Date().toISOString() })); } catch { /* ignore */ }
    }
    try { userProps = { ...JSON.parse((await storage.getItem(K_USERPROPS)) || "{}"), ...userProps }; } catch { /* keep in-memory */ }
    try { externalId = externalId ?? (await storage.getItem(K_EXTERNAL)) ?? null; } catch { /* keep in-memory */ }
    try { queue = [...JSON.parse((await storage.getItem(K_QUEUE)) || "[]"), ...queue]; } catch { /* keep in-memory queue */ }
    optedOut = options.startOptedOut ? (await storage.getItem(K_OPTOUT)) !== "0" : (await storage.getItem(K_OPTOUT)) === "1";
    log("ready, user", userId, firstOpen ? "(new)" : "");

    if (firstOpen) enqueue({ name: "first_open", ts: new Date().toISOString() });
    newSession();
    enqueue({ name: "app_foreground", sessionId: sessionId!, ts: new Date().toISOString() });
    preQueue.forEach((e) => enqueue({ ...e, sessionId: e.sessionId ?? sessionId! }));
    lastActiveAt = Date.now();

    timer = setInterval(() => { void flush(); }, cfg!.flushIntervalSec * 1000);
    if (options.autoTrackSessions !== false) bindAppState();
    void flush();
  })();
}

function bindAppState() {
  const rn = RN;
  if (!rn?.AppState) return;
  appStateSub = rn.AppState.addEventListener("change", (state: string) => {
    if (state === "active") {
      if (Date.now() - lastActiveAt > cfg!.sessionTimeoutMs) newSession();
      enqueue({ name: "app_foreground", sessionId: sessionId ?? undefined, ts: new Date().toISOString() });
      lastActiveAt = Date.now();
    } else {
      lastActiveAt = Date.now();
      enqueue({ name: "app_background", sessionId: sessionId ?? undefined, ts: new Date().toISOString() });
      void flush();
    }
  });
}

/** Track a custom event, e.g. track("purchase_completed", { plan: "annual" }). */
export function track(name: string, props?: Props): void {
  if (!name) return;
  enqueue({ name, screen: currentScreen, sessionId: sessionId ?? undefined, props, ts: new Date().toISOString() });
}

/** Track a screen view, e.g. screen("onboarding_1") or screen("paywall"). */
export function screen(name: string, props?: Props): void {
  if (!name) return;
  currentScreen = name;
  enqueue({ name: "screen_view", screen: name, sessionId: sessionId ?? undefined, props, ts: new Date().toISOString() });
}

/** Money events. Amounts are in the purchase currency (e.g. 29.99 + "EUR"); the dashboard converts to approximate USD. */
export interface PurchaseInfo {
  /** Store product id, e.g. "pro_yearly". */
  productId: string;
  /** Price paid in `currency`. 0 for a free trial. */
  amount?: number;
  /** ISO 4217 code, e.g. "USD". Defaults to USD. */
  currency?: string;
  /** Store transaction id. Strongly recommended: the same transaction is never counted twice. */
  transactionId?: string;
  /** "week" | "month" | "year" | "lifetime" | "consumable" or your own label. */
  period?: string;
  /** Subscriptions: id of the first transaction of this subscription (same on every renewal). */
  originalTransactionId?: string;
  /** Subscriptions: when the paid period ends (Date or ISO string). The backend expires it after that. */
  expiresAt?: Date | string;
  /** Subscriptions: false once cancelled but still active until `expiresAt`. */
  autoRenew?: boolean;
  /** Any extra properties (kept on the event). */
  props?: Props;
}
type PurchaseKind = "purchase" | "renewal" | "trial_started" | "refund" | "cancel" | "subscription_sync" | "subscription_expired";
function money(kind: PurchaseKind, info: PurchaseInfo): void {
  if (!info?.productId) return;
  const { productId, amount, currency, transactionId, period, props, originalTransactionId, expiresAt, autoRenew } = info;
  track(kind, {
    ...props, productId, amount: amount ?? 0, currency: currency ?? "USD", transactionId: transactionId ?? null,
    period: period ?? null, originalTransactionId: originalTransactionId ?? null,
    expiresAt: expiresAt ? new Date(expiresAt).toISOString() : null, autoRenew: autoRenew ?? null,
  });
}
/** First or one-time purchase (also use for consumables and lifetime unlocks). */
export function purchase(info: PurchaseInfo): void { money("purchase", info); }
/** Subscription renewal. */
export function renewal(info: PurchaseInfo): void { money("renewal", info); }
/** Free trial started (amount 0). A later purchase/renewal by the same user counts as a trial conversion. */
export function trialStarted(info: PurchaseInfo): void { money("trial_started", info); }
/** Refund (subtracts from revenue). */
export function refund(info: PurchaseInfo): void { money("refund", info); }
/** Subscription cancelled (auto-renew turned off). Zero amount. */
export function cancelSubscription(info: PurchaseInfo): void { money("cancel", info); }

/** Marks a subscription expired right away (the app saw the store report it as ended). Safe to repeat. */
export function subscriptionExpired(info: PurchaseInfo): void { money("subscription_expired", info); }

/** Refreshes the subscription row without counting revenue (existing subscriber seen when the SDK is first added). */
export function subscriptionSync(info: PurchaseInfo, startedAt?: Date | string): void {
  money("subscription_sync", { ...info, props: { ...info.props, startedAt: startedAt ? new Date(startedAt).toISOString() : null } });
}

/** Link this device's anonymous user to your own account id (e.g. after sign-in). Persisted until reset(). */
export function identify(accountId: string, props?: Props): void {
  if (!accountId) return;
  externalId = String(accountId).slice(0, 128);
  void readyPromise.then(() => storage.setItem(K_EXTERNAL, externalId as string).catch(() => {}));
  if (props) setUserProperties(props);
}

/** Attach properties to the user profile (merged, persisted). */
export function setUserProperties(props: Props): void {
  userProps = { ...userProps, ...props };
  void readyPromise.then(() => storage.setItem(K_USERPROPS, JSON.stringify(userProps)).catch(() => {}));
}

export async function flush(): Promise<void> {
  await readyPromise;
  if (!cfg || !userId || optedOut || flushing || queue.length === 0) return;
  if (Date.now() < backoffUntil) return;
  flushing = true;
  try {
    while (queue.length > 0) {
      const batch = queue.slice(0, MAX_BATCH);
      const ctrl = typeof AbortController !== "undefined" ? new AbortController() : null;
      const to = setTimeout(() => ctrl?.abort(), 10000);
      let status = 0;
      try {
        const res = await cfg.fetch(cfg.endpoint, {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({ appKey: cfg.appKey, environment: cfg.environment, user: { id: userId, ...(externalId ? { externalId } : {}), ...deviceInfo(), props: userProps }, events: batch }),
          signal: ctrl?.signal,
        });
        status = res.status;
      } catch (e) {
        log("network error", String(e));
      } finally { clearTimeout(to); }

      const retryable = status === 0 || status >= 500 || status === 429 || status === 408;
      if (status >= 200 && status < 300) {
        queue.splice(0, batch.length);
        backoffUntil = 0;
        log("sent", batch.length);
      } else if (!retryable) {
        queue.splice(0, batch.length); // permanent rejection (bad key etc): drop, don't loop forever
        log("dropped batch, status", status);
      } else {
        backoffUntil = Date.now() + 30_000;
        break;
      }
    }
  } finally {
    flushing = false;
    schedulePersist();
  }
}

export function getUserId(): string | null { return userId; }

/** @internal Used by the Store module: who is this user and how do I reach the backend. */
export interface StoreContext {
  appKey: string; baseUrl: string; debug: boolean; userId: string; account: string | null;
  fetch: typeof fetch; storage: KeyValueStorage;
}
/** @internal Resolves once init() has loaded the user id; null if init() was never called. */
export async function _storeContext(): Promise<StoreContext | null> {
  await readyPromise;
  if (!cfg || !userId) return null;
  return {
    appKey: cfg.appKey, baseUrl: cfg.endpoint.replace(/\/[^/]*\/?$/, "/sdk"), debug: cfg.environment === "debug",
    userId, account: externalId, fetch: cfg.fetch, storage,
  };
}
/** @internal Synchronous identity, for instant entitlement reads. */
export function _identity(): { userId: string | null; account: string | null } { return { userId, account: externalId }; }
/** @internal */
export function _log(...a: any[]): void { log(...a); }

/** Stop collecting and delete queued events (call from a consent screen). */
export async function optOut(): Promise<void> {
  await readyPromise;
  optedOut = true; queue = [];
  await storage.setItem(K_OPTOUT, "1").catch(() => {});
  await storage.removeItem(K_QUEUE).catch(() => {});
}
export async function optIn(): Promise<void> {
  await readyPromise;
  optedOut = false;
  await storage.setItem(K_OPTOUT, "0").catch(() => {});
}

/** Forget this user and start fresh with a new ID (e.g. on "delete my data"). */
export async function reset(): Promise<void> {
  await readyPromise;
  queue = []; userProps = {}; externalId = null;
  userId = uuid();
  await storage.setItem(K_USER, JSON.stringify({ id: userId, createdAt: new Date().toISOString() })).catch(() => {});
  await storage.removeItem(K_USERPROPS).catch(() => {});
  await storage.removeItem(K_EXTERNAL).catch(() => {});
  await storage.removeItem(K_QUEUE).catch(() => {});
  newSession();
}

/** Stop timers/listeners (mainly for tests). */
export function shutdown(): void {
  if (timer) clearInterval(timer);
  appStateSub?.remove();
  timer = null; appStateSub = null; started = false; cfg = null;
  backoffUntil = 0; flushing = false;
}

/** React Navigation helper: pass the returned handlers to <NavigationContainer>. */
export function createNavigationTracker(ref: { getCurrentRoute(): { name: string } | undefined }) {
  let prev: string | undefined;
  const handle = () => {
    const r = ref.getCurrentRoute();
    if (r && r.name !== prev) { prev = r.name; screen(r.name); }
  };
  return { onReady: handle, onStateChange: handle };
}
