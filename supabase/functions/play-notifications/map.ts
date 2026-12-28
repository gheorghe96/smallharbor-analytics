// Pure mapping of a Google Play real-time developer notification (plus the purchase it points at) to what we store.
// No I/O: easy to test. Notification type numbers are from the Play Developer API (SubscriptionNotification).
export interface Money { currencyCode?: string; units?: string; nanos?: number }
export interface LineItem {
  productId?: string; expiryTime?: string; latestSuccessfulOrderId?: string;
  autoRenewingPlan?: { autoRenewEnabled?: boolean; recurringPrice?: Money };
  offerDetails?: { basePlanId?: string; offerId?: string };
}
export interface Sub {
  startTime?: string; subscriptionState?: string; latestOrderId?: string; linkedPurchaseToken?: string; testPurchase?: unknown;
  externalAccountIdentifiers?: { obfuscatedExternalAccountId?: string };
  lineItems?: LineItem[];
}

export type Op =
  | { op: "purchase"; kind: "purchase" | "renewal" | "refund" }
  | { op: "state"; action: "force_expired" | "auto_renew_on" | "auto_renew_off" | "extend" }
  | { op: "ignore"; why: string };

export const SUBSCRIPTION_TYPES: Record<number, string> = {
  1: "SUBSCRIPTION_RECOVERED", 2: "SUBSCRIPTION_RENEWED", 3: "SUBSCRIPTION_CANCELED", 4: "SUBSCRIPTION_PURCHASED",
  5: "SUBSCRIPTION_ON_HOLD", 6: "SUBSCRIPTION_IN_GRACE_PERIOD", 7: "SUBSCRIPTION_RESTARTED", 8: "SUBSCRIPTION_PRICE_CHANGE_CONFIRMED",
  9: "SUBSCRIPTION_DEFERRED", 10: "SUBSCRIPTION_PAUSED", 11: "SUBSCRIPTION_PAUSE_SCHEDULE_CHANGED", 12: "SUBSCRIPTION_REVOKED",
  13: "SUBSCRIPTION_EXPIRED", 17: "SUBSCRIPTION_ITEMS_CHANGED", 18: "SUBSCRIPTION_CANCELLATION_SCHEDULED",
  19: "SUBSCRIPTION_PRICE_CHANGE_UPDATED", 20: "SUBSCRIPTION_PENDING_PURCHASE_CANCELED", 22: "SUBSCRIPTION_PRICE_STEP_UP_CONSENT_UPDATED",
};

export function mapSubscription(type: number): Op {
  switch (type) {
    case 4: return { op: "purchase", kind: "purchase" };
    case 2: case 1: return { op: "purchase", kind: "renewal" };       // RECOVERED: payment went through after a hold or grace period
    case 12: return { op: "purchase", kind: "refund" };               // REVOKED: refunded or charged back
    case 13: return { op: "state", action: "force_expired" };
    case 3: case 18: return { op: "state", action: "auto_renew_off" }; // access continues until the end date
    case 7: return { op: "state", action: "auto_renew_on" };
    case 9: return { op: "state", action: "extend" };
    default: return { op: "ignore", why: SUBSCRIPTION_TYPES[type] ?? `type_${type}` };
  }
}

export type Voided = { op: "refund_onetime"; orderId: string } | { op: "ignore"; why: string };

/**
 * VoidedPurchaseNotification: { purchaseToken, orderId, productType (1 = subscription, 2 = one-time), refundType (1 = full, 2 = quantity-based partial) }.
 * Subscriptions are already refunded through SUBSCRIPTION_REVOKED, so only one-time products (lifetime) are acted on here.
 */
export function mapVoided(v: { orderId?: unknown; productType?: unknown; refundType?: unknown }): Voided {
  if (Number(v.productType) === 1) return { op: "ignore", why: "subscription refund is handled by SUBSCRIPTION_REVOKED" };
  if (Number(v.productType) !== 2) return { op: "ignore", why: `product type ${v.productType}` };
  if (Number(v.refundType) === 2) return { op: "ignore", why: "partial (quantity) refund" };
  const orderId = typeof v.orderId === "string" ? v.orderId.trim() : "";
  if (!orderId) return { op: "ignore", why: "no order id" };
  return { op: "refund_onetime", orderId };
}

export const toIso = (s?: string): string | null => {
  const t = s ? Date.parse(s) : NaN;
  return Number.isFinite(t) ? new Date(t).toISOString() : null;
};

export function amountOf(m?: Money): number {
  if (!m) return 0;
  const n = Number(m.units ?? 0) + (m.nanos ?? 0) / 1e9;
  return Number.isFinite(n) && n > 0 ? Math.round(n * 1e4) / 1e4 : 0;
}

/** "pro" + base plan "monthly" -> "pro:monthly", the id the app reports too, so both sides name a plan the same way. */
export function productOf(sub: Sub, fallback?: string): string | null {
  const li = sub.lineItems?.[0];
  const id = li?.productId ?? fallback;
  if (!id) return null;
  const plan = li?.offerDetails?.basePlanId;
  return plan ? `${id}:${plan}` : id;
}

export function periodOf(sub: Sub): string {
  const plan = (sub.lineItems?.[0]?.offerDetails?.basePlanId ?? "").toLowerCase();
  if (plan.includes("year") || plan.includes("annual")) return "year";
  if (plan.includes("week")) return "week";
  return "month";
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export function userOf(sub: Sub): string | null {
  const id = sub.externalAccountIdentifiers?.obfuscatedExternalAccountId;
  return id && UUID.test(id) ? id : null;
}

/** License-tester purchases carry `testPurchase`; they are 'debug' so they never count as real revenue. */
export function envOf(sub: { testPurchase?: unknown }): "debug" | "release" {
  return sub.testPurchase ? "debug" : "release";
}
