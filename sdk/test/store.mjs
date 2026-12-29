import { createRequire } from "node:module";
import assert from "node:assert/strict";
const require = createRequire(import.meta.url);
let sdk = require("../dist/index.js");
let { Store, StoreError, _store } = sdk;
const fresh = () => { sdk.shutdown(); delete require.cache[require.resolve("../dist/index.js")]; sdk = require("../dist/index.js"); ({ Store, StoreError, _store } = sdk); };

const mem = new Map();
const storage = { getItem: async (k) => mem.get(k) ?? null, setItem: async (k, v) => void mem.set(k, v), removeItem: async (k) => void mem.delete(k) };
const KEY = "shk_" + "b".repeat(32);

// ---- fake backend (the sdk edge function)
let online = true;
const hits = [];
let entitled = null; // what the server says
const offeringsWire = { current: { key: "default", packages: [
  { id: "p1", kind: "monthly", appleProductId: "pro_monthly", googleProductId: "pro:monthly", entitlements: ["pro"] },
  { id: "p2", kind: "lifetime", appleProductId: "pro_life", googleProductId: "pro_life", entitlements: ["pro"] },
] }, offerings: [] };
const reply = () => ({ entitlements: entitled ? { pro: entitled } : {}, cacheUntil: new Date(Date.now() + 3600e3).toISOString().replace("Z", "123Z"), serverTime: new Date().toISOString() });
const fakeFetch = async (url, init) => {
  const route = url.split("/").pop();
  if (route === "ingest") return { status: 200, json: async () => ({}) };
  if (!online) throw new Error("offline");
  const body = JSON.parse(init.body);
  hits.push({ route, body, url });
  if (route === "offerings") return { status: 200, json: async () => offeringsWire };
  if (route === "entitlements") return { status: 200, json: async () => reply() };
  if (route === "login") return { status: 200, json: async () => reply() };
  if (route === "validate") {
    if (body.signedTransaction === "bad") return { status: 401, json: async () => ({ error: "invalid_signature" }) };
    if (body.signedTransaction === "expired" || body.purchaseToken === "expired") { entitled = null; return { status: 200, json: async () => reply() }; }
    entitled = { active: true, productId: "pro_monthly", expiresAt: new Date(Date.now() + 3600e3).toISOString(), willRenew: true, isTrial: false };
    return { status: 200, json: async () => reply() };
  }
  return { status: 404, json: async () => ({}) };
};

// ---- fake native store
function fakeAdapter(os) {
  const a = { platform: os, listeners: { p: new Set(), f: new Set() }, finished: [], owned: [], next: null, bought: [] };
  a.connect = async () => {};
  a.getProducts = async (items) => items.map((i) => ({ id: i.productId, title: i.productId, displayPrice: "$4.99", price: 4.99, currency: "USD", offerToken: i.basePlanId ? "tok-" + i.basePlanId : undefined, raw: {} }));
  a.buy = async (req) => { a.bought.push(req); setTimeout(() => a.next?.(), 0); };
  a.onPurchase = (cb) => { a.listeners.p.add(cb); return () => a.listeners.p.delete(cb); };
  a.onFailure = (cb) => { a.listeners.f.add(cb); return () => a.listeners.f.delete(cb); };
  a.getOwned = async () => a.owned;
  a.sync = async () => {};
  a.finish = async (p) => { a.finished.push(p.transactionId); };
  a.emit = (p) => a.listeners.p.forEach((cb) => cb(p));
  a.fail = (f) => a.listeners.f.forEach((cb) => cb(f));
  return a;
}
const purchase = (id, token = "jws-" + id, extra = {}) => ({ productId: "pro_monthly", token, pending: false, transactionId: id, expiresAtMs: Date.now() + 3600e3, raw: {}, ...extra });

sdk.init({ appKey: KEY, endpoint: "http://x/functions/v1/ingest", storage, fetch: fakeFetch, flushIntervalSec: 3600, debug: false });
const ios = fakeAdapter("ios");
_store.setAdapter(ios);

// start -> offerings with live prices, and the base URL is derived from the ingest URL
await Store.start();
const off = await Store.offerings();
assert.equal(off.key, "default");
assert.equal(off.packages.length, 2);
assert.equal(off.packages[0].displayPrice, "$4.99");
assert.equal(off.packages[0].productId, "pro_monthly");
assert.ok(hits.find((h) => h.route === "offerings").url.startsWith("http://x/functions/v1/sdk/"));
assert.equal(hits.find((h) => h.route === "offerings").body.appKey, KEY);
console.log("offerings: ok");

assert.equal(Store.isEntitled("pro"), false);

// purchase success: validated by the server, finished only afterwards, entitlement active
const seen = [];
const unsub = Store.subscribe((e) => seen.push(Object.keys(e).filter((k) => e[k].active)));
ios.next = () => ios.emit(purchase("t1"));
const out = await Store.purchase(off.packages[0]);
assert.equal(out.status, "success");
assert.equal(Store.isEntitled("pro"), true);
assert.deepEqual(ios.finished, ["t1"]);
assert.equal(ios.bought[0].userId, sdk.getUserId());
assert.ok(hits.some((h) => h.route === "validate" && h.body.signedTransaction === "jws-t1"));
assert.ok(seen.some((s) => s.includes("pro")));
console.log("purchase + finish after validation + subscribe: ok");

// cancelled
ios.next = () => ios.fail({ cancelled: true, code: "user-cancelled", message: "x" });
assert.equal((await Store.purchase(off.packages[0])).status, "cancelled");

// pending: nothing validated or finished
hits.length = 0; ios.finished.length = 0;
ios.next = () => ios.emit(purchase("t2", "jws-t2", { pending: true }));
assert.equal((await Store.purchase(off.packages[0])).status, "pending");
assert.equal(hits.filter((h) => h.route === "validate").length, 0);
assert.equal(ios.finished.length, 0);
console.log("cancel + pending: ok");

// an old expired transaction coming back must not report success
await Store.logOut(); // new anonymous user, cache cleared
assert.equal(Store.isEntitled("pro"), false);
entitled = null;
ios.next = () => ios.emit(purchase("t3", "expired"));
await assert.rejects(Store.purchase(off.packages[0]), (e) => e instanceof StoreError && e.code === "not_active");
console.log("not_active instead of false success: ok");

// server rejection surfaces and the transaction is not finished
ios.finished.length = 0;
ios.next = () => ios.emit(purchase("t4", "bad"));
await assert.rejects(Store.purchase(off.packages[0]), (e) => e instanceof StoreError && e.code === "rejected");
assert.equal(ios.finished.length, 0);

// offline: paid but backend unreachable -> local unlock, not finished, then server wins on refresh
online = false;
ios.next = () => ios.emit(purchase("t5"));
const offline = await Store.purchase(off.packages[0]);
assert.equal(offline.status, "success");
assert.equal(Store.isEntitled("pro"), true);
assert.ok(!ios.finished.includes("t5"));
online = true;
console.log("offline local grant (unfinished): ok");

// cache survives restart (same storage, fresh process state)
fresh();
sdk.init({ appKey: KEY, endpoint: "http://x/functions/v1/ingest", storage, fetch: fakeFetch, flushIntervalSec: 3600, debug: false });
const ios2 = fakeAdapter("ios"); _store.setAdapter(ios2);
await sdk.flush();
assert.equal(Store.isEntitled("pro"), false, "before start() the cache is not loaded yet");
ios2.owned = [purchase("t5")];
await Store.start();
await new Promise((r) => setTimeout(r, 50));
assert.equal(Store.isEntitled("pro"), true);
assert.ok(ios2.finished.includes("t5"), "the unfinished purchase is re-validated and finished on next launch");
console.log("restart: cache loaded, unfinished purchase re-validated: ok");

// restore transfers: owned purchase validated for this user
ios2.finished.length = 0; ios2.owned = [purchase("t6")];
const restored = await Store.restore();
assert.ok(restored.pro?.active);
assert.ok(ios2.finished.includes("t6"));

// logIn links the account and sends accountId
hits.length = 0;
await Store.logIn("acct-1");
assert.equal(hits.find((h) => h.route === "login").body.accountId, "acct-1");
console.log("restore + logIn: ok");

// Android: package id "product:plan" -> sku + offer token, token validated with productId (lifetime -> inapp)
fresh();
sdk.init({ appKey: KEY, endpoint: "http://x/functions/v1/ingest", storage: { getItem: async () => null, setItem: async () => {}, removeItem: async () => {} }, fetch: fakeFetch, flushIntervalSec: 3600 });
const and = fakeAdapter("android"); _store.setAdapter(and);
await Store.start();
const aoff = await Store.offerings();
assert.equal(aoff.packages[0].productId, "pro:monthly");
assert.equal(aoff.packages[0]._product.offerToken, "tok-monthly");
hits.length = 0;
and.next = () => and.emit({ productId: "pro", token: "gp-token-1", pending: false, transactionId: "GPA.1", raw: {} });
assert.equal((await Store.purchase(aoff.packages[0])).status, "success");
const v = hits.find((h) => h.route === "validate").body;
assert.equal(v.purchaseToken, "gp-token-1"); assert.equal(v.productId, "pro"); assert.equal(v.productType, undefined);
hits.length = 0;
and.next = () => and.emit({ productId: "pro_life", token: "gp-token-2", pending: false, transactionId: "GPA.2", raw: {} });
await Store.purchase(aoff.packages[1]);
assert.equal(hits.find((h) => h.route === "validate").body.productType, "inapp");
console.log("android: offer token, token validation, lifetime inapp: ok");

// offline at launch: start() fails, then the store reconnects on its own (backoff), and offerings()/onReady recover
fresh();
sdk.init({ appKey: KEY, endpoint: "http://x/functions/v1/ingest", storage, fetch: fakeFetch, flushIntervalSec: 3600 });
const flaky = fakeAdapter("android");
let tries = 0;
flaky.connect = async () => { tries++; if (tries < 3) throw new Error("Billing client not ready"); };
_store.setAdapter(flaky);
_store.engine.retryBaseMs = 10;
let ready = 0;
Store.onReady(() => { ready++; });
await assert.rejects(Store.start(), (e) => e.code === "billing_unavailable");
await new Promise((r) => setTimeout(r, 200));
assert.ok(tries >= 3, "retried in the background: " + tries);
assert.equal(ready, 1, "onReady fired once when the connection came back");
assert.ok((await Store.offerings()).packages.length > 0);

// offerings() on its own reconnects too (paywall opened right after an offline launch)
fresh();
sdk.init({ appKey: KEY, endpoint: "http://x/functions/v1/ingest", storage, fetch: fakeFetch, flushIntervalSec: 3600 });
const lazy = fakeAdapter("android");
let up = false;
lazy.connect = async () => { if (!up) throw new Error("Billing client not ready"); };
_store.setAdapter(lazy);
_store.engine.retryBaseMs = 60_000;   // no background retry during this check
await assert.rejects(Store.offerings(), (e) => e.code === "billing_unavailable");
up = true;
assert.ok((await Store.offerings()).packages.length > 0, "second offerings() reconnects without a manual start()");
_store.engine.retryBaseMs = 3000;
console.log("offline start: background retry, onReady, lazy reconnect: ok");

// expiry: once the end date passes, access is gone even from the cache and even with no server answer
fresh();
sdk.init({ appKey: KEY, endpoint: "http://x/functions/v1/ingest", storage, fetch: fakeFetch, flushIntervalSec: 3600 });
const exp = fakeAdapter("ios"); _store.setAdapter(exp);
await Store.start();
const expOff = await Store.offerings();
exp.next = () => exp.emit(purchase("t-exp"));
await Store.purchase(expOff.packages[0]);
assert.equal(Store.isEntitled("pro"), true, "entitled right after purchase");
const realNow = _store.engine.now;                 // the engine holds its own clock reference (Date.now at construction)
_store.engine.now = () => Date.now() + 2 * 3600e3;  // 2 h later; the subscription ended after 1 h
assert.equal(Store.isEntitled("pro"), false, "lapsed entitlement is not served from the cache");
assert.deepEqual(Store.entitlements(), {}, "entitlements() is empty after expiry");
_store.engine.now = realNow;
console.log("expiry: lapsed entitlement not served from cache: ok");

// without an IAP library: a clear error, never a crash
fresh();
sdk.init({ appKey: KEY, endpoint: "http://x/functions/v1/ingest", storage, fetch: fakeFetch, flushIntervalSec: 3600 });
await assert.rejects(Store.start(), (e) => e.code === "no_iap_library");
console.log("no expo-iap: clear error: ok");

unsub(); sdk.shutdown();
console.log("store tests passed");
