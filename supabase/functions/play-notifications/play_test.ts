// deno test --allow-all
import { assert, assertEquals } from "jsr:@std/assert@1";
import { amountOf, envOf, mapSubscription, mapVoided, periodOf, productOf, toIso, userOf } from "./map.ts";
import { signAssertion } from "./google.ts";

Deno.test("notification types map to the right operation", () => {
  assertEquals(mapSubscription(4), { op: "purchase", kind: "purchase" });
  assertEquals(mapSubscription(2), { op: "purchase", kind: "renewal" });
  assertEquals(mapSubscription(1), { op: "purchase", kind: "renewal" });
  assertEquals(mapSubscription(12), { op: "purchase", kind: "refund" });
  assertEquals(mapSubscription(13), { op: "state", action: "force_expired" });
  assertEquals(mapSubscription(3), { op: "state", action: "auto_renew_off" });
  assertEquals(mapSubscription(18), { op: "state", action: "auto_renew_off" });
  assertEquals(mapSubscription(7), { op: "state", action: "auto_renew_on" });
  assertEquals(mapSubscription(5), { op: "ignore", why: "SUBSCRIPTION_ON_HOLD" });
  assertEquals(mapSubscription(99), { op: "ignore", why: "type_99" });
});

Deno.test("voided purchases: only full refunds of one-time products are acted on", () => {
  assertEquals(mapVoided({ productType: 2, refundType: 1, orderId: "GPA.1111-2222-3333-44444" }), { op: "refund_onetime", orderId: "GPA.1111-2222-3333-44444" });
  assertEquals(mapVoided({ productType: "2", orderId: " GPA.1 " }), { op: "refund_onetime", orderId: "GPA.1" });
  assertEquals(mapVoided({ productType: 1, orderId: "GPA.x" }).op, "ignore");   // subscriptions: SUBSCRIPTION_REVOKED covers it
  assertEquals(mapVoided({ productType: 2, refundType: 2, orderId: "GPA.x" }), { op: "ignore", why: "partial (quantity) refund" });
  assertEquals(mapVoided({ productType: 2 }), { op: "ignore", why: "no order id" });
  assertEquals(mapVoided({}).op, "ignore");
});

Deno.test("price, product, period and user come out of a purchase", () => {
  const sub = {
    lineItems: [{ productId: "pro", offerDetails: { basePlanId: "yearly" }, autoRenewingPlan: { recurringPrice: { currencyCode: "USD", units: "19", nanos: 990000000 } } }],
    externalAccountIdentifiers: { obfuscatedExternalAccountId: "d82bf614-42d5-4d36-bfcb-9d1e7242e5d6" },
  };
  assertEquals(amountOf(sub.lineItems[0].autoRenewingPlan.recurringPrice), 19.99);
  assertEquals(productOf(sub), "pro:yearly");
  assertEquals(periodOf(sub), "year");
  assertEquals(userOf(sub), "d82bf614-42d5-4d36-bfcb-9d1e7242e5d6");
  assertEquals(userOf({ externalAccountIdentifiers: { obfuscatedExternalAccountId: "not-a-uuid" } }), null);
  assertEquals(productOf({}, "pro"), "pro");
  assertEquals(periodOf({ lineItems: [{ offerDetails: { basePlanId: "monthly" } }] }), "month");
  assertEquals(amountOf(undefined), 0);
  assertEquals(toIso("2026-12-27T13:41:41.123Z"), "2026-12-27T13:41:41.123Z");
  assertEquals(toIso(undefined), null);
});

Deno.test("service-account assertion is a valid RS256 JWT", async () => {
  const kp = await crypto.subtle.generateKey({ name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" }, true, ["sign", "verify"]);
  const pkcs8 = new Uint8Array(await crypto.subtle.exportKey("pkcs8", kp.privateKey));
  let bin = ""; for (const b of pkcs8) bin += String.fromCharCode(b);
  const pem = `-----BEGIN PRIVATE KEY-----\n${btoa(bin).match(/.{1,64}/g)!.join("\n")}\n-----END PRIVATE KEY-----\n`;
  const jwt = await signAssertion({ client_email: "sa@example.iam.gserviceaccount.com", private_key: pem }, "scope-x", 1000);
  const [h, b, s] = jwt.split(".");
  const dec = (x: string) => JSON.parse(atob(x.replace(/-/g, "+").replace(/_/g, "/")));
  assertEquals(dec(h), { alg: "RS256", typ: "JWT" });
  const claims = dec(b);
  assertEquals(claims.iss, "sa@example.iam.gserviceaccount.com");
  assertEquals(claims.scope, "scope-x");
  assertEquals(claims.aud, "https://oauth2.googleapis.com/token");
  assertEquals(claims.exp - claims.iat, 3000);
  const sig = Uint8Array.from(atob(s.replace(/-/g, "+").replace(/_/g, "/") + "=".repeat((4 - (s.length % 4)) % 4)), (c) => c.charCodeAt(0));
  assert(await crypto.subtle.verify("RSASSA-PKCS1-v1_5", kp.publicKey, sig, new TextEncoder().encode(`${h}.${b}`)));
});

Deno.test("license-tester purchases are debug, real ones release", () => {
  assertEquals(envOf({ testPurchase: {} }), "debug");
  assertEquals(envOf({}), "release");
  assertEquals(envOf({ testPurchase: undefined }), "release");
  assertEquals(envOf({ testPurchase: null }), "release");
});
