import { createRequire } from "node:module";
import assert from "node:assert/strict";
const require = createRequire(import.meta.url);
const sdk = require("../dist/index.js");
const { Store, _store } = sdk;

const mem = new Map();
const storage = { getItem: async (k) => mem.get(k) ?? null, setItem: async (k, v) => void mem.set(k, v), removeItem: async (k) => void mem.delete(k) };
const KEY = "shk_" + "c".repeat(32);

// ---- fake backend with a wallet
let online = true;
let enabled = false;
let wallet = { subscription: 80, extra: 20, bonus: 0, total: 100, nextExpiry: "2027-01-05T10:00:00.123456Z" };
const hits = [];
const offeringsWire = { current: { key: "default", packages: [
  { id: "p1", kind: "weekly", appleProductId: "pix_week", googleProductId: "pix:week", entitlements: ["pro"], credits: 100 },
  { id: "p2", kind: "custom", appleProductId: "pix_pack50", googleProductId: "pix_pack50", entitlements: [], credits: 50, consumable: true },
] }, offerings: [] };
const fakeFetch = async (url, init) => {
  const route = url.split("/").pop();
  if (route === "ingest") return { status: 200, json: async () => ({}) };
  if (!online) throw new Error("offline");
  const body = JSON.parse(init.body);
  hits.push({ route, body });
  const ok = (j) => ({ status: 200, json: async () => j });
  if (route === "offerings") return ok(offeringsWire);
  if (route === "credits") return ok(enabled ? { enabled: true, credits: wallet } : { enabled: false });
  if (route === "login") return ok({ entitlements: {}, cacheUntil: new Date(Date.now() + 3600e3).toISOString() });
  if (route === "entitlements") return ok({ entitlements: {}, cacheUntil: new Date(Date.now() + 3600e3).toISOString() });
  if (route === "validate") {
    wallet = { ...wallet, extra: wallet.extra + 50, total: wallet.total + 50 };
    const sub = body.signedTransaction === "jws-ts1";
    return ok({ entitlements: sub ? { pro: { active: true, productId: "pix_week", expiresAt: new Date(Date.now() + 7 * 86400e3).toISOString(), willRenew: true, isTrial: false } } : {},
      cacheUntil: new Date(Date.now() + 3600e3).toISOString(), credits: wallet, grantedCredits: 50, consumable: body.purchaseToken ? true : undefined });
  }
  return { status: 404, json: async () => ({}) };
};

function fakeAdapter(os) {
  const a = { platform: os, listeners: { p: new Set(), f: new Set() }, finished: [], bought: [], productReqs: [], next: null };
  a.connect = async () => {};
  a.getProducts = async (items) => { a.productReqs.push(items); return items.map((i) => ({ id: i.productId, title: i.productId, displayPrice: "$4.99", price: 4.99, currency: "USD", offerToken: i.basePlanId ? "tok" : undefined, raw: {} })); };
  a.buy = async (req) => { a.bought.push(req); setTimeout(() => a.next?.(), 0); };
  a.onPurchase = (cb) => { a.listeners.p.add(cb); return () => a.listeners.p.delete(cb); };
  a.onFailure = (cb) => { a.listeners.f.add(cb); return () => a.listeners.f.delete(cb); };
  a.getOwned = async () => [];
  a.sync = async () => {};
  a.finish = async (p, lifetime, consumable) => { a.finished.push({ id: p.transactionId, consumable: consumable === true }); };
  a.emit = (p) => a.listeners.p.forEach((cb) => cb(p));
  return a;
}
const buy = (id, productId) => ({ productId, token: "jws-" + id, pending: false, transactionId: id, expiresAtMs: null, raw: {} });

sdk.init({ appKey: KEY, endpoint: "http://x/functions/v1/ingest", storage, fetch: fakeFetch, flushIntervalSec: 3600, debug: false });
const ios = fakeAdapter("ios");
_store.setAdapter(ios);

// an app without credits: null, nothing to afford, no error
assert.equal(await Store.credits(), null);
assert.equal(Store.cachedCredits(), null);
assert.equal(Store.canAfford(1), false);
console.log("credits off: null, no error: ok");

// credits on: balance by kind, expiry parsed, canAfford from the cache, subscribers told
enabled = true;
const seen = [];
const unsub = Store.subscribeCredits((c) => seen.push(c?.total ?? null));
const c = await Store.credits();
assert.equal(c.subscription, 80); assert.equal(c.extra, 20); assert.equal(c.total, 100);
assert.ok(c.nextExpiry instanceof Date && c.nextExpiry.getUTCFullYear() === 2027);
assert.equal(Store.canAfford(100), true);
assert.equal(Store.canAfford(101), false);
assert.equal(Store.canAfford(-1), false);
assert.equal(Store.canAfford(NaN), false);
assert.deepEqual(seen, [null, 100]);
console.log("credits(), canAfford, subscribeCredits: ok");

// offerings carry credits + consumable; the pack is fetched as a one-time product
await Store.start();
const off = await Store.offerings();
const sub = off.packages.find((p) => p.id === "p1"), pack = off.packages.find((p) => p.id === "p2");
assert.equal(sub.credits, 100); assert.equal(sub.consumable, false);
assert.equal(pack.credits, 50); assert.equal(pack.consumable, true);
const items = ios.productReqs.at(-1);
assert.equal(items.find((i) => i.productId === "pix_pack50").subscription, false);
assert.equal(items.find((i) => i.productId === "pix_week").subscription, true);
console.log("offerings: credits + consumable, pack is a one-time product: ok");

// buying a pack: validated, credits reported, consumed (not just finished) only after the server answered
ios.next = () => ios.emit(buy("tp1", "pix_pack50"));
const out = await Store.purchase(pack);
assert.equal(out.status, "success");
assert.equal(out.grantedCredits, 50);
assert.equal(out.credits.total, 150);
assert.equal(out.creditsPending, undefined);
assert.deepEqual(ios.finished.at(-1), { id: "tp1", consumable: true });
assert.equal(Store.cachedCredits().total, 150);
assert.equal(seen.at(-1), 150);
console.log("pack purchase: credits granted, consumed after validation: ok");

// a subscription purchase is finished normally (not consumed)
ios.next = () => ios.emit(buy("ts1", "pix_week"));
const so = await Store.purchase(sub);
assert.equal(so.status, "success");
assert.equal(ios.finished.at(-1).consumable, false);
console.log("subscription not consumed: ok");

// Android: the server says it is consumable even before offerings are known
const droid = fakeAdapter("android");
_store.setAdapter(droid);
await Store.start();
await Store.offerings();
droid.next = () => droid.emit({ productId: "pix_pack50", token: "play-token", pending: false, transactionId: "go1", raw: {} });
const ao = await Store.purchase((await Store.offerings()).packages.find((p) => p.id === "p2"));
assert.equal(ao.status, "success");
assert.deepEqual(droid.finished.at(-1), { id: "go1", consumable: true });
console.log("android pack consumed: ok");

// paid while the backend is unreachable: reported as pending credits, left unfinished so the next start adds them
_store.setAdapter(ios);
await Store.start();
const pack2 = (await Store.offerings()).packages.find((p) => p.id === "p2");
const finishedBefore = ios.finished.length;
online = false;
ios.next = () => ios.emit(buy("tp2", "pix_pack50"));
const off2 = await Store.purchase(pack2);
assert.equal(off2.status, "success");
assert.equal(off2.creditsPending, true);
assert.equal(off2.grantedCredits, 0);
assert.equal(ios.finished.length, finishedBefore, "not finished while the server has not confirmed");
// offline reads fall back to the cache
assert.ok((await Store.credits()).total >= 150);
online = true;
console.log("offline pack: credits pending, unfinished, cache served: ok");

// logOut forgets the wallet; the account's wallet is fetched after logIn
await Store.logOut();
assert.equal(Store.cachedCredits(), null);
assert.equal(Store.canAfford(1), false);
assert.equal(seen.at(-1), null);
assert.equal(mem.get("@smallharbor/store/credits"), undefined);
console.log("logOut clears the wallet: ok");

unsub(); sdk.shutdown();
console.log("credits tests passed");
