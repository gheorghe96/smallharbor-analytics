import assert from "node:assert/strict";
import { createRequire } from "node:module";
const { buildSubscriptions } = createRequire(import.meta.url)("../dist/index.js");

const pk = (id, kind, price, extra = {}) => ({
  id, kind, entitlements: ["pro"], productId: `app.${id}`, title: id, displayPrice: `$${price}`, price, currency: "USD",
  credits: 0, consumable: false, ...extra,
});
const offering = { key: "o", packages: [pk("weekly", "weekly", 3), pk("monthly", "monthly", 9), pk("yearly", "annual", 48)] };
let checks = 0;
const ok = (c, m) => { assert.ok(c, m); checks++; };

// no entitlements
let r = buildSubscriptions(offering, {});
ok(r.plans.length === 3 && r.current === null && r.active.length === 0, "empty state");
const by = Object.fromEntries(r.plans.map((p) => [p.id, p]));
ok(Math.abs(by.weekly.perMonth - 13) < 1e-9, "weekly per month = 3*52/12");
ok(by.monthly.perMonth === 9 && by.yearly.perMonth === 4, "monthly/yearly per month");
ok(by.weekly.savingsPercent === 0 && by.monthly.savingsPercent === 31 && by.yearly.savingsPercent === 69, "savings vs dearest");
ok(by.yearly.bestValue && !by.monthly.bestValue && r.best.id === "yearly", "best value");
ok(by.weekly.period === "week" && by.yearly.period === "year", "periods");
ok(by.yearly.perMonthDisplay.includes("4"), "formatted per month");

// owned yearly
const exp = new Date(Date.now() + 86400000);
r = buildSubscriptions(offering, { pro: { active: true, productId: "app.yearly", expiresAt: exp, willRenew: true, isTrial: true } });
ok(r.current?.id === "yearly" && r.current.willRenew && r.current.isTrial && r.current.expiresAt === exp, "current plan");
ok(r.plans.filter((p) => p.owned).length === 1 && r.active[0] === "pro", "only the matching product is owned");

// android product:plan id, inactive entitlement, credit pack, lifetime, single plan, no offering
r = buildSubscriptions({ key: "o", packages: [pk("m", "monthly", 5, { productId: "sub:base" })] }, { pro: { active: true, productId: "sub", expiresAt: null, willRenew: false, isTrial: false } });
ok(r.current?.id === "m" && r.best === null && r.plans[0].savingsPercent === 0, "android product:plan match, no comparison with one plan");
r = buildSubscriptions(offering, { pro: { active: false, productId: "app.yearly", expiresAt: null, willRenew: false, isTrial: false } });
ok(r.current === null && r.active.length === 0, "inactive is not owned");
r = buildSubscriptions({ key: "o", packages: [pk("pack", "custom", 5, { consumable: true, credits: 100, entitlements: [] }), pk("life", "lifetime", 99)] },
  { pro: { active: true, productId: "app.life", expiresAt: null, willRenew: false, isTrial: false } });
ok(r.plans[0].period === "once" && r.plans[0].perMonth === undefined && !r.plans[0].owned && r.plans[0].credits === 100, "credit pack");
ok(r.current?.id === "life" && r.plans[1].period === "lifetime" && r.best === null, "lifetime");
r = buildSubscriptions(null, {});
ok(r.plans.length === 0 && r.current === null, "null offering");
console.log(`plans: ${checks} checks passed`);
