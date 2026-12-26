import { createRequire } from "node:module";
import assert from "node:assert/strict";
const require = createRequire(import.meta.url);
const sdk = require("../dist/index.js");

const mem = new Map();
const storage = {
  getItem: async (k) => mem.get(k) ?? null,
  setItem: async (k, v) => void mem.set(k, v),
  removeItem: async (k) => void mem.delete(k),
};
const calls = [];
let fail = 0;
const fakeFetch = async (url, init) => {
  const body = JSON.parse(init.body);
  if (fail > 0) { fail--; return { status: 503 }; }
  calls.push(body); return { status: 200 };
};
const KEY = "shk_" + "a".repeat(32);

sdk.track("early_event");               // before init: must be buffered
sdk.init({ appKey: KEY, endpoint: "http://x/ingest", storage, fetch: fakeFetch, flushIntervalSec: 3600 });
sdk.screen("onboarding_1");
sdk.track("button_tap", { id: "cta" });
sdk.setUserProperties({ plan: "free" });
await sdk.flush();
await new Promise((r) => setTimeout(r, 50));
await sdk.flush();

assert.equal(calls[0].environment, "release");
const names = calls.flatMap((c) => c.events.map((e) => e.name));
console.log("events:", names.join(", "));
for (const n of ["first_open", "session_start", "app_foreground", "early_event", "screen_view", "button_tap"])
  assert.ok(names.includes(n), "missing " + n);
const uid = calls[0].user.id;
assert.match(uid, /^[0-9a-f-]{36}$/);
assert.equal(calls[0].appKey, KEY);
assert.equal(calls.at(-1).user.props.plan, "free");
assert.ok(calls.flatMap((c) => c.events).find((e) => e.name === "button_tap").screen === "onboarding_1");

// retry on 5xx keeps events
fail = 1; calls.length = 0;
sdk.track("retry_me"); await sdk.flush();
assert.equal(calls.length, 0);
console.log("5xx kept in queue: ok");

// same user id after restart
sdk.shutdown();
sdk.init({ appKey: KEY, endpoint: "http://x/ingest", storage, fetch: fakeFetch, flushIntervalSec: 3600 });
await sdk.flush();
assert.equal(sdk.getUserId(), uid);
assert.ok(!calls.flatMap((c) => c.events).some((e) => e.name === "first_open"), "first_open must fire once");
console.log("persistent user id + single first_open: ok");
sdk.shutdown();

// debug flag tags environment
const calls2 = [];
sdk.init({ appKey: KEY, endpoint: "http://x/ingest", storage: { getItem: async () => null, setItem: async () => {}, removeItem: async () => {} },
  fetch: async (u, i) => { calls2.push(JSON.parse(i.body)); return { status: 200 }; }, debug: true, flushIntervalSec: 3600 });
await sdk.flush();
await new Promise((r) => setTimeout(r, 100));
assert.equal(calls2[0].environment, "debug");
console.log("debug:true -> environment debug: ok");
sdk.shutdown();


// identify + purchase events
sdk.shutdown();
const calls3 = [];
sdk.init({ appKey: KEY, endpoint: "http://x/ingest", storage: { getItem: async () => null, setItem: async () => {}, removeItem: async () => {} },
  fetch: async (u, i) => { calls3.push(JSON.parse(i.body)); return { status: 200 }; }, flushIntervalSec: 3600 });
sdk.identify("acct_42", { plan: "pro" });
sdk.trialStarted({ productId: "pro_year", currency: "EUR", transactionId: "t1", period: "year" });
sdk.purchase({ productId: "pro_year", amount: 29.99, currency: "EUR", transactionId: "t2", period: "year", props: { source: "paywall" } });
sdk.refund({ productId: "pro_year", amount: 29.99, currency: "EUR", transactionId: "t3" });
sdk.purchase({ productId: "" }); // ignored
await sdk.flush();
await new Promise((r) => setTimeout(r, 50));
await sdk.flush();
const ev3 = calls3.flatMap((c) => c.events);
const p = ev3.find((e) => e.name === "purchase");
assert.deepEqual([p.props.productId, p.props.amount, p.props.currency, p.props.transactionId, p.props.period, p.props.source], ["pro_year", 29.99, "EUR", "t2", "year", "paywall"]);
assert.equal(ev3.filter((e) => ["trial_started", "purchase", "refund"].includes(e.name)).length, 3);
assert.equal(calls3.at(-1).user.externalId, "acct_42");
assert.equal(calls3.at(-1).user.props.plan, "pro");
console.log("identify + purchase events: ok");
sdk.shutdown();
console.log("SMOKE OK");
process.exit(0);
