// Turns an offering plus the user's entitlements into plans that are ready to render on a paywall: prices per month,
// savings against the dearest plan, a best-value flag and what the user already owns. Pure functions, no native calls.

import type { Entitlements, Offering, Package, PackageKind } from "./store-core";

export type PlanPeriod = "week" | "month" | "year" | "lifetime" | "once" | "custom";

export interface Plan {
  id: string;
  kind: PackageKind;
  title: string;
  /** Store product id for this platform. */
  productId: string;
  /** Localised price of one period, as the store shows it, e.g. "$4.99". */
  displayPrice: string;
  price?: number;
  currency?: string;
  period: PlanPeriod;
  /** Length of one billing period in months (a week is 12/52); null for lifetime, credit packs and custom plans. */
  periodMonths: number | null;
  /** Price normalised to one month, e.g. 3.99 for a 47.88 yearly plan. Undefined when it cannot be worked out. */
  perMonth?: number;
  /** `perMonth` formatted in the store currency, e.g. "$3.99". */
  perMonthDisplay?: string;
  /** How much cheaper per month this plan is than the dearest subscription plan, in whole percent. 0 for the dearest. */
  savingsPercent: number;
  /** The subscription plan with the biggest saving (only set when at least two subscription plans are compared). */
  bestValue: boolean;
  entitlements: string[];
  /** Credits each purchase or paid period adds; 0 when none. */
  credits: number;
  /** A credit pack: a one-time purchase that can be bought again. */
  consumable: boolean;
  /** The user owns this plan right now (active subscription or lifetime). Always false for credit packs. */
  owned: boolean;
  expiresAt: Date | null;
  willRenew: boolean;
  isTrial: boolean;
  /** The package to hand to `Store.purchase()`. */
  package: Package;
}

export interface Subscriptions {
  /** Every plan of the current offering, in the order set in the dashboard. */
  plans: Plan[];
  /** The plan the user owns right now (the one that grants access), or null. */
  current: Plan | null;
  /** The best-value subscription plan, or null. */
  best: Plan | null;
  /** Entitlement keys that are active right now. */
  active: string[];
}

const MONTHS: Partial<Record<PackageKind, number>> = {
  weekly: 12 / 52, monthly: 1, two_month: 2, three_month: 3, six_month: 6, annual: 12,
};

function periodOf(p: Package): PlanPeriod {
  if (p.consumable) return "once";
  switch (p.kind) {
    case "weekly": return "week";
    case "monthly": case "two_month": case "three_month": case "six_month": return "month";
    case "annual": return "year";
    case "lifetime": return "lifetime";
    default: return "custom";
  }
}

export function formatMoney(amount: number, currency?: string): string {
  try { return new Intl.NumberFormat(undefined, { style: "currency", currency: currency || "USD" }).format(amount); }
  catch { return `${currency ? currency + " " : ""}${amount.toFixed(2)}`; }
}

// Android subscription product ids are "product:basePlan"; the backend reports the entitlement's product without the plan.
const baseProduct = (id: string) => id.split(":")[0];

export function buildSubscriptions(offering: Offering | null, ents: Entitlements): Subscriptions {
  const packages = offering?.packages ?? [];
  const active = Object.entries(ents).filter(([, e]) => e.active).map(([k]) => k);

  const plans: Plan[] = packages.map((pkg) => {
    const periodMonths = pkg.consumable ? null : (MONTHS[pkg.kind] ?? null);
    const perMonth = periodMonths && pkg.price != null ? pkg.price / periodMonths : undefined;
    // Owned = an active entitlement this package unlocks, granted by this very product.
    let hit: Entitlements[string] | undefined;
    if (!pkg.consumable) {
      for (const key of pkg.entitlements) {
        const e = ents[key];
        if (e?.active && baseProduct(e.productId) === baseProduct(pkg.productId)) { hit = e; break; }
      }
    }
    return {
      id: pkg.id, kind: pkg.kind, title: pkg.title, productId: pkg.productId,
      displayPrice: pkg.displayPrice, price: pkg.price, currency: pkg.currency,
      period: periodOf(pkg), periodMonths,
      perMonth, perMonthDisplay: perMonth != null ? formatMoney(perMonth, pkg.currency) : undefined,
      savingsPercent: 0, bestValue: false,
      entitlements: pkg.entitlements, credits: pkg.credits, consumable: pkg.consumable,
      owned: !!hit, expiresAt: hit?.expiresAt ?? null, willRenew: hit?.willRenew ?? false, isTrial: hit?.isTrial ?? false,
      package: pkg,
    };
  });

  // Savings against the dearest subscription, per month. Only meaningful when there is something to compare.
  const subs = plans.filter((p) => p.perMonth != null);
  let best: Plan | null = null;
  if (subs.length >= 2) {
    const top = Math.max(...subs.map((p) => p.perMonth as number));
    for (const p of subs) {
      p.savingsPercent = top > 0 ? Math.max(0, Math.round((1 - (p.perMonth as number) / top) * 100)) : 0;
      if (p.savingsPercent > 0 && (!best || p.savingsPercent > best.savingsPercent)) best = p;
    }
    if (best) best.bestValue = true;
  }

  // Several plans can be "owned" at once (a lifetime bought on top of a subscription): the lifetime one wins, then the latest expiry.
  const owned = plans.filter((p) => p.owned);
  const current = owned.sort((a, b) => {
    if (a.kind === "lifetime" !== (b.kind === "lifetime")) return a.kind === "lifetime" ? -1 : 1;
    return (b.expiresAt?.getTime() ?? Infinity) - (a.expiresAt?.getTime() ?? Infinity);
  })[0] ?? null;

  return { plans, current, best, active };
}
