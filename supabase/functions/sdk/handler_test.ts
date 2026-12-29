import { assert, assertEquals } from "jsr:@std/assert@1";
import { type AppRow, cacheUntil, type Deps, type Entitlements, handle } from "./handler.ts";

const KEY = "shk_" + "a".repeat(32);
const USER = "8910eb1a-1111-4222-8333-444455556666";
const NOW = new Date("2026-12-28T12:00:00Z");
const APP: AppRow = { id: "app-1", bundle_id: "com.example.app", package_name: null };

function fake(over: Partial<Deps> = {}) {
  const calls: { bound: any[]; linked: any[] } = { bound: [], linked: [] };
  const deps: Deps = {
    app: async (k) => (k === KEY ? APP : null),
    offerings: async () => ({ current: { key: "default", packages: [{ id: "p1", kind: "annual", appleProductId: "pro_yearly", googleProductId: null, entitlements: ["pro"] }] }, all: [] }),
    entitlements: async () => ({}),
    bind: async (a) => { calls.bound.push(a); },
    link: async (app, account, user) => { calls.linked.push({ app, account, user }); return true; },
    verify: async () => ({
      bundleId: "com.example.app", originalTransactionId: "1000", transactionId: "1001", productId: "pro_yearly",
      type: "Auto-Renewable Subscription", environment: "Sandbox", purchaseDate: Date.parse("2026-12-28T11:00:00Z"),
      expiresDate: Date.parse("2027-12-28T11:00:00Z"), price: 29990, currency: "USD",
    }),
    play: null,
    now: () => NOW,
    ...over,
  };
  return { deps, calls };
}
const post = (route: string, body: unknown) =>
  new Request(`https://x.supabase.co/functions/v1/sdk/${route}`, { method: "POST", body: JSON.stringify(body) });
const PRO: Entitlements = { pro: { active: true, productId: "pro_yearly", expiresAt: "2027-12-28T11:00:00.000Z", willRenew: true, isTrial: false } };

Deno.test("rejects bad or unknown app keys", async () => {
  const { deps } = fake();
  assertEquals((await handle(post("offerings", { appKey: "nope" }), deps)).status, 401);
  assertEquals((await handle(post("offerings", { appKey: "shk_" + "b".repeat(32) }), deps)).status, 401);
});

Deno.test("offerings returns the current offering", async () => {
  const { deps } = fake();
  const r = await handle(post("offerings", { appKey: KEY }), deps);
  assertEquals(r.status, 200);
  const j = await r.json();
  assertEquals(j.current.packages[0].appleProductId, "pro_yearly");
  assertEquals(j.current.packages[0].entitlements, ["pro"]);
});

Deno.test("entitlements needs a valid user id and reports a cache deadline", async () => {
  const { deps } = fake({ entitlements: async () => PRO });
  assertEquals((await handle(post("entitlements", { appKey: KEY, appUserId: "x" }), deps)).status, 400);
  const r = await handle(post("entitlements", { appKey: KEY, appUserId: USER }), deps);
  const j = await r.json();
  assertEquals(j.entitlements.pro.active, true);
  assertEquals(j.cacheUntil, "2027-01-04T12:00:00.000Z"); // a week: the subscription runs for a year
});

Deno.test("validate: sandbox transaction binds to the debug environment and returns entitlements", async () => {
  const { deps, calls } = fake({ entitlements: async (_a, env) => (env === "debug" ? PRO : {}) });
  const r = await handle(post("validate", { appKey: KEY, appUserId: USER, signedTransaction: "jws", accountId: "acct-1" }), deps);
  assertEquals(r.status, 200);
  const j = await r.json();
  assertEquals(j.environment, "debug");
  assertEquals(j.entitlements.pro.productId, "pro_yearly");
  assertEquals(calls.bound.length, 1);
  assertEquals(calls.bound[0].env, "debug");
  assertEquals(calls.bound[0].originalTxn, "1000");
  assertEquals(calls.bound[0].period, "year");
  assertEquals(calls.bound[0].trial, false);
  assertEquals(calls.linked[0].account, "acct-1");
});

Deno.test("validate: the client cannot choose the environment", async () => {
  const { deps, calls } = fake();
  await handle(post("validate", { appKey: KEY, appUserId: USER, signedTransaction: "jws", environment: "release" }), deps);
  assertEquals(calls.bound[0].env, "debug"); // the signed transaction says Sandbox
});

Deno.test("validate: a bad signature is rejected and nothing is stored", async () => {
  const { deps, calls } = fake({ verify: async () => { throw new Error("bad_chain"); } });
  const r = await handle(post("validate", { appKey: KEY, appUserId: USER, signedTransaction: "jws" }), deps);
  assertEquals(r.status, 401);
  assertEquals(calls.bound.length, 0);
});

Deno.test("validate: another app's transaction is rejected", async () => {
  const { deps, calls } = fake({ verify: async () => ({ bundleId: "com.other.app", originalTransactionId: "1", productId: "x", type: "Auto-Renewable Subscription", environment: "Production" }) });
  const r = await handle(post("validate", { appKey: KEY, appUserId: USER, signedTransaction: "jws" }), deps);
  assertEquals(r.status, 403);
  assertEquals(calls.bound.length, 0);
});

Deno.test("validate: Xcode/local environments and consumables are refused", async () => {
  const base = { bundleId: "com.example.app", originalTransactionId: "1", productId: "x" };
  let { deps } = fake({ verify: async () => ({ ...base, type: "Auto-Renewable Subscription", environment: "Xcode" }) });
  assertEquals((await handle(post("validate", { appKey: KEY, appUserId: USER, signedTransaction: "j" }), deps)).status, 400);
  ({ deps } = fake({ verify: async () => ({ ...base, type: "Consumable", environment: "Production" }) }));
  assertEquals((await handle(post("validate", { appKey: KEY, appUserId: USER, signedTransaction: "j" }), deps)).status, 400);
});

Deno.test("validate: free trial and refund are flagged", async () => {
  const { deps, calls } = fake({
    verify: async () => ({
      bundleId: "com.example.app", originalTransactionId: "5", productId: "pro_yearly", type: "Auto-Renewable Subscription",
      environment: "Production", offerType: 1, price: 0, revocationDate: Date.parse("2026-12-28T11:30:00Z"),
      purchaseDate: Date.parse("2026-12-28T11:00:00Z"), expiresDate: Date.parse("2027-01-04T11:00:00Z"),
    }),
  });
  await handle(post("validate", { appKey: KEY, appUserId: USER, signedTransaction: "j" }), deps);
  assertEquals(calls.bound[0].trial, true);
  assertEquals(calls.bound[0].refunded, true);
  assertEquals(calls.bound[0].env, "release");
});

Deno.test("login links the account and returns entitlements; too many devices is a 409", async () => {
  let { deps, calls } = fake({ entitlements: async () => PRO });
  const r = await handle(post("login", { appKey: KEY, appUserId: USER, accountId: "acct-1" }), deps);
  assertEquals(r.status, 200);
  assertEquals(calls.linked.length, 1);
  ({ deps } = fake({ link: async () => false }));
  assertEquals((await handle(post("login", { appKey: KEY, appUserId: USER, accountId: "acct-1" }), deps)).status, 409);
  assertEquals((await handle(post("login", { appKey: KEY, appUserId: USER }), deps)).status, 400);
});

Deno.test("server errors do not leak details", async () => {
  const { deps } = fake({ entitlements: async () => { throw new Error("secret db detail"); } });
  const r = await handle(post("entitlements", { appKey: KEY, appUserId: USER }), deps);
  assertEquals(r.status, 500);
  assert(!(await r.text()).includes("secret"));
});

Deno.test("cacheUntil: soonest expiry, at most a week", () => {
  assertEquals(cacheUntil({}, NOW), "2027-01-04T12:00:00.000Z");
  const soon: Entitlements = { pro: { ...PRO.pro, expiresAt: "2026-12-29T00:00:00.000Z" } };
  assertEquals(cacheUntil(soon, NOW), "2026-12-29T00:00:00.000Z");
  const past: Entitlements = { pro: { ...PRO.pro, expiresAt: "2026-12-01T00:00:00.000Z" } };
  assertEquals(cacheUntil(past, NOW), NOW.toISOString());
});

// ---- Google Play ----------------------------------------------------------------------------------------
import type { Play } from "./handler.ts";
const TOKEN = "t".repeat(40);
const ANDROID: AppRow = { ...APP, package_name: "com.example.android" };
const SUB = {
  startTime: "2026-12-28T10:00:00Z", subscriptionState: "SUBSCRIPTION_STATE_ACTIVE",
  lineItems: [{ productId: "pro", expiryTime: "2027-01-28T10:00:00Z", autoRenewingPlan: { autoRenewEnabled: true }, offerDetails: { basePlanId: "monthly" } }],
} as any;
function androidFake(play: Partial<Play>, app: AppRow = ANDROID, over: Partial<Deps> = {}) {
  const f = fake({ app: async (k) => (k === KEY ? app : null), play: { subscription: async () => SUB, product: async () => ({}), ...play }, ...over });
  return f;
}
const pv = (b: object) => post("validate", { appKey: KEY, appUserId: USER, purchaseToken: TOKEN, ...b });

Deno.test("android: subscription is verified with Google and bound by token, named product:plan", async () => {
  const seen: string[] = [];
  const { deps, calls } = androidFake({ subscription: async (pkg, token) => { seen.push(pkg, token); return SUB; } }, ANDROID, { entitlements: async () => PRO });
  const r = await handle(pv({ productId: "pro" }), deps);
  assertEquals(r.status, 200);
  assertEquals(seen, ["com.example.android", TOKEN]);
  const b = calls.bound[0];
  assertEquals(b.originalTxn, TOKEN);
  assertEquals(b.product, "pro:monthly");
  assertEquals(b.period, "month");
  assertEquals(b.env, "release");
  assertEquals(b.expires, "2027-01-28T10:00:00.000Z");
  assertEquals(b.autoRenew, true);
  assertEquals((await r.json()).entitlements.pro.active, true);
});

Deno.test("android: falls back to the bundle id when no package name is set", async () => {
  const seen: string[] = [];
  const { deps } = androidFake({ subscription: async (pkg) => { seen.push(pkg); return SUB; } }, APP);
  await handle(pv({}), deps);
  assertEquals(seen, ["com.example.app"]);
});

Deno.test("android: a license-tester purchase is tagged debug", async () => {
  const { deps, calls } = androidFake({ subscription: async () => ({ ...SUB, testPurchase: {} }) });
  await handle(pv({}), deps);
  assertEquals(calls.bound[0].env, "debug");
});

Deno.test("android: a pending purchase is not bound and not unlocked", async () => {
  const { deps, calls } = androidFake({ subscription: async () => ({ ...SUB, subscriptionState: "SUBSCRIPTION_STATE_PENDING" }) });
  const r = await handle(pv({}), deps);
  assertEquals(r.status, 200);
  assertEquals((await r.json()).pending, true);
  assertEquals(calls.bound.length, 0);
});

Deno.test("android: Google rejecting the token is a 400, an outage is a retryable 503", async () => {
  let { deps, calls } = androidFake({ subscription: async () => { throw new Error("google_api_404"); } });
  let r = await handle(pv({}), deps);
  assertEquals(r.status, 400);
  assertEquals(calls.bound.length, 0);
  ({ deps } = androidFake({ subscription: async () => { throw new Error("google_api_500"); } }));
  r = await handle(pv({}), deps);
  assertEquals(r.status, 503);
});

Deno.test("android: not configured, or no package, is reported clearly", async () => {
  let { deps } = fake({ app: async () => ANDROID });
  assertEquals((await handle(pv({}), deps)).status, 503);
  ({ deps } = androidFake({}, { id: "app-1", bundle_id: null, package_name: null }));
  assertEquals((await handle(pv({}), deps)).status, 409);
});

Deno.test("android: one-time (lifetime) product is keyed by order id, refund flagged", async () => {
  let { deps, calls } = androidFake({ product: async () => ({ purchaseState: 0, orderId: "GPA.1234", purchaseTimeMillis: "1798459200000", purchaseType: 0 }) });
  let r = await handle(pv({ productType: "inapp", productId: "lifetime" }), deps);
  assertEquals(r.status, 200);
  assertEquals(calls.bound[0].originalTxn, "GPA.1234");
  assertEquals(calls.bound[0].period, "lifetime");
  assertEquals(calls.bound[0].product, "lifetime");
  assertEquals(calls.bound[0].env, "debug");
  assertEquals(calls.bound[0].refunded, false);
  ({ deps, calls } = androidFake({ product: async () => ({ purchaseState: 1, orderId: "GPA.1234" }) }));
  await handle(pv({ productType: "inapp", productId: "lifetime" }), deps);
  assertEquals(calls.bound[0].refunded, true);
  assertEquals((await handle(pv({ productType: "inapp" }), deps)).status, 400);
});

// ---- Wallet (credits) -----------------------------------------------------------------------------------
import type { Balance, Credits } from "./handler.ts";
const SKEY = "shs_" + "c".repeat(32);
const WALLET_APP: AppRow = { ...APP, package_name: "com.example.android", credits_enabled: true };
const BAL = (total: number): Balance => ({ subscription: total, extra: 0, bonus: 0, total, nextExpiry: null });

function creditsFake(over: Partial<Credits> = {}, app: AppRow = WALLET_APP) {
  const log: { spend: any[]; refund: any[]; bonus: any[]; grants: any[] } = { spend: [], refund: [], bonus: [], grants: [] };
  let total = 100;
  const credits: Credits = {
    productKind: async (_a, p) => (p.startsWith("pack") ? "consumable" : "subscription"),
    owner: async (_a, user, account) => (account ? `a:${account}` : user ? `u:${user}` : null),
    balance: async () => BAL(total),
    spend: async (a, o, cost, req, reason) => {
      log.spend.push({ a, o, cost, req, reason });
      if (total < cost) return { ok: false, error: "insufficient_credits", balance: BAL(total), shortBy: cost - total };
      total -= cost; return { ok: true, spent: cost, balance: BAL(total) };
    },
    refund: async (a, o, req) => { log.refund.push({ a, o, req }); return req === "unknown" ? { ok: false, error: "unknown_request" } : { ok: true, balance: BAL(total) }; },
    bonus: async (a, o, amount, note, key) => { log.bonus.push({ a, o, amount, note, key }); return { ok: true, balance: BAL(total) }; },
    grantPurchase: async (g) => { log.grants.push(g); return { granted: 100 }; },
    ...over,
  };
  const f = fake({ app: async (k) => (k === KEY ? app : null), serverApp: async (k) => (k === SKEY ? app : null), credits });
  return { ...f, log, setTotal: (n: number) => { total = n; } };
}
const sp = (route: string, body: unknown, key: string | null = SKEY) =>
  new Request(`https://x.supabase.co/functions/v1/sdk/${route}`, {
    method: "POST", body: JSON.stringify(body), headers: key ? { authorization: `Bearer ${key}` } : {},
  });

Deno.test("wallet server routes: the server key is required and checked", async () => {
  const { deps } = creditsFake();
  assertEquals((await handle(sp("credits-balance", { userId: USER }, null), deps)).status, 401);
  assertEquals((await handle(sp("credits-balance", { userId: USER }, "shs_nope"), deps)).status, 401);
  assertEquals((await handle(sp("credits-balance", { userId: USER }, "shs_" + "d".repeat(32)), deps)).status, 401);
  // the public app key is not a server key
  assertEquals((await handle(sp("credits-balance", { userId: USER }, KEY), deps)).status, 401);
  assertEquals((await handle(sp("credits-balance", { userId: USER }), deps)).status, 200);
});

Deno.test("wallet server routes: refused when the app has no wallet or the deployment lacks it", async () => {
  let { deps } = creditsFake({}, { ...WALLET_APP, credits_enabled: false });
  const r = await handle(sp("credits-balance", { userId: USER }), deps);
  assertEquals(r.status, 409);
  assertEquals((await r.json()).error, "credits_disabled");
  ({ deps } = fake());
  assertEquals((await handle(sp("credits-balance", { userId: USER }), deps)).status, 503);
});

Deno.test("wallet server routes: a wallet is named by accountId or userId", async () => {
  const { deps, log } = creditsFake();
  assertEquals((await handle(sp("credits-balance", {}), deps)).status, 400);
  assertEquals((await handle(sp("credits-balance", { userId: "not-a-uuid" }), deps)).status, 400);
  await handle(sp("credits-spend", { accountId: "acct-1", cost: 5, requestId: "r1" }), deps);
  await handle(sp("credits-spend", { userId: USER, cost: 5, requestId: "r2" }), deps);
  assertEquals(log.spend.map((s) => s.o), ["a:acct-1", `u:${USER}`]);
});

Deno.test("wallet: check says whether the user can afford a cost, without changing anything", async () => {
  const { deps, log } = creditsFake();
  let j = await (await handle(sp("credits-check", { userId: USER, cost: 60 }), deps)).json();
  assertEquals([j.ok, j.shortBy], [true, 0]);
  j = await (await handle(sp("credits-check", { userId: USER, cost: 130 }), deps)).json();
  assertEquals([j.ok, j.shortBy, j.balance.total], [false, 30, 100]);
  assertEquals(log.spend.length, 0);
  assertEquals((await handle(sp("credits-check", { userId: USER, cost: 0 }), deps)).status, 400);
});

Deno.test("wallet: spend validates input and maps results to status codes", async () => {
  const { deps } = creditsFake();
  for (const bad of [0, -1, 1.5, "5", null, 1_000_001]) {
    assertEquals((await handle(sp("credits-spend", { userId: USER, cost: bad, requestId: "r" }), deps)).status, 400, `cost ${bad}`);
  }
  assertEquals((await handle(sp("credits-spend", { userId: USER, cost: 5 }), deps)).status, 400);
  assertEquals((await handle(sp("credits-spend", { userId: USER, cost: 5, requestId: "x".repeat(129) }), deps)).status, 400);
  let r = await handle(sp("credits-spend", { userId: USER, cost: 5, requestId: "r1", reason: "image" }), deps);
  assertEquals(r.status, 200);
  assertEquals((await r.json()).balance.total, 95);
  r = await handle(sp("credits-spend", { userId: USER, cost: 500, requestId: "r2" }), deps);
  assertEquals(r.status, 402);
  assertEquals((await r.json()).error, "insufficient_credits");
});

Deno.test("wallet: spend conflicts and refunded requests are 409", async () => {
  let { deps } = creditsFake({ spend: async () => ({ ok: false, error: "request_conflict" }) });
  assertEquals((await handle(sp("credits-spend", { userId: USER, cost: 5, requestId: "r" }), deps)).status, 409);
  ({ deps } = creditsFake({ spend: async () => ({ ok: false, status: "refunded", already: true }) }));
  assertEquals((await handle(sp("credits-spend", { userId: USER, cost: 5, requestId: "r" }), deps)).status, 409);
});

Deno.test("wallet: refund and grant", async () => {
  const { deps, log } = creditsFake();
  assertEquals((await handle(sp("credits-refund", { userId: USER, requestId: "r1" }), deps)).status, 200);
  assertEquals((await handle(sp("credits-refund", { userId: USER, requestId: "unknown" }), deps)).status, 404);
  assertEquals((await handle(sp("credits-refund", { userId: USER }), deps)).status, 400);
  assertEquals((await handle(sp("credits-grant", { userId: USER, amount: 20, note: "gift", key: "k1" }), deps)).status, 200);
  assertEquals(log.bonus[0].amount, 20);
  assertEquals(log.bonus[0].key, "k1");
  assertEquals((await handle(sp("credits-grant", { userId: USER, amount: -5 }), deps)).status, 400);
  assertEquals((await handle(sp("credits-nope", { userId: USER }), deps)).status, 404);
});

Deno.test("wallet client route: balance with the public app key, nothing when the app has no wallet", async () => {
  let { deps } = creditsFake();
  let j = await (await handle(post("credits", { appKey: KEY, appUserId: USER }), deps)).json();
  assertEquals([j.enabled, j.credits.total], [true, 100]);
  assertEquals((await handle(post("credits", { appKey: KEY, appUserId: "x" }), deps)).status, 400);
  ({ deps } = creditsFake({}, { ...WALLET_APP, credits_enabled: false }));
  j = await (await handle(post("credits", { appKey: KEY, appUserId: USER }), deps)).json();
  assertEquals(j, { enabled: false });
  // the client route cannot spend: it is not a server route
  assertEquals((await handle(post("credits-spend", { appKey: KEY, appUserId: USER, cost: 1, requestId: "r" }), deps)).status, 401);
});

Deno.test("validate (apple): a paid subscription grants credits by transaction id and reports the wallet", async () => {
  const { deps, log } = creditsFake();
  const j = await (await handle(post("validate", { appKey: KEY, appUserId: USER, signedTransaction: "jws", accountId: "acct-1" }), deps)).json();
  assertEquals(log.grants.length, 1);
  assertEquals(log.grants[0].ref, "1001");
  assertEquals(log.grants[0].subTxn, "1000");
  assertEquals(log.grants[0].product, "pro_yearly");
  assertEquals(log.grants[0].env, "debug");
  assertEquals([j.grantedCredits, j.credits.total], [100, 100]);
});

Deno.test("validate (apple): trials and refunded transactions grant nothing; apps without a wallet are untouched", async () => {
  const sub = { bundleId: "com.example.app", originalTransactionId: "5", transactionId: "6", productId: "pro", type: "Auto-Renewable Subscription", environment: "Production" };
  let { deps, log } = creditsFake({}, WALLET_APP);
  deps.verify = async () => ({ ...sub, offerType: 1, price: 0 } as any);
  await handle(post("validate", { appKey: KEY, appUserId: USER, signedTransaction: "j" }), deps);
  deps.verify = async () => ({ ...sub, revocationDate: 1 } as any);
  await handle(post("validate", { appKey: KEY, appUserId: USER, signedTransaction: "j" }), deps);
  assertEquals(log.grants.length, 0);
  ({ deps, log } = creditsFake({}, { ...WALLET_APP, credits_enabled: false }));
  const j = await (await handle(post("validate", { appKey: KEY, appUserId: USER, signedTransaction: "j" }), deps)).json();
  assertEquals(log.grants.length, 0);
  assertEquals(j.credits, undefined);
});

Deno.test("validate (apple): a consumable credit pack needs the wallet, is not bound as a subscription, grants once", async () => {
  const pack = { bundleId: "com.example.app", originalTransactionId: "9", transactionId: "9a", productId: "pack500", type: "Consumable", environment: "Sandbox" };
  let { deps, calls } = fake({ verify: async () => pack as any });
  assertEquals((await handle(post("validate", { appKey: KEY, appUserId: USER, signedTransaction: "j" }), deps)).status, 400);
  const f = creditsFake();
  f.deps.verify = async () => pack as any;
  const r = await handle(post("validate", { appKey: KEY, appUserId: USER, signedTransaction: "j" }), f.deps);
  assertEquals(r.status, 200);
  assertEquals(f.calls.bound.length, 0);
  assertEquals([f.log.grants[0].ref, f.log.grants[0].subTxn, f.log.grants[0].product], ["9a", null, "pack500"]);
  calls = calls;
});

Deno.test("validate (android): subscription grants by latest order id; one-time pack is consumable and not bound", async () => {
  const f = creditsFake();
  f.deps.play = {
    subscription: async () => ({ ...SUB, latestOrderId: "GPA.3333-0000-0000-00001" }),
    product: async () => ({ purchaseState: 0, orderId: "GPA.9999", purchaseTimeMillis: "1798459200000", purchaseType: 1 }),
  };
  let j = await (await handle(pv({ productId: "pro" }), f.deps)).json();
  assertEquals([f.log.grants[0].ref, f.log.grants[0].subTxn, f.log.grants[0].product], ["GPA.3333-0000-0000-00001", TOKEN.slice(0, 128), "pro:monthly"]);
  assertEquals(j.grantedCredits, 100);
  j = await (await handle(pv({ productType: "inapp", productId: "pack500" }), f.deps)).json();
  assertEquals(j.consumable, true);
  assertEquals(f.calls.bound.length, 1); // only the subscription was bound
  assertEquals([f.log.grants[1].ref, f.log.grants[1].subTxn, f.log.grants[1].product], ["GPA.9999", null, "pack500"]);
  // a cancelled/refunded one-time purchase grants nothing
  f.deps.play = { subscription: async () => SUB, product: async () => ({ purchaseState: 1, orderId: "GPA.1" }) };
  await handle(pv({ productType: "inapp", productId: "pack500" }), f.deps);
  assertEquals(f.log.grants.length, 2);
});
