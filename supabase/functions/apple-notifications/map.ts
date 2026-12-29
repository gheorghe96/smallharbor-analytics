// Pure mapping of an App Store Server Notification (v2) to what we store. No I/O: easy to test.
export interface Tx {
  transactionId?: string; originalTransactionId?: string; productId?: string; bundleId?: string;
  purchaseDate?: number; expiresDate?: number; type?: string; appAccountToken?: string; offerType?: number;
  price?: number; currency?: string; revocationDate?: number;
}
export interface Renewal { autoRenewStatus?: number }
export interface Notification { notificationType: string; subtype?: string; notificationUUID?: string }

export type Op =
  | { op: "purchase"; kind: "purchase" | "renewal" | "trial_started" | "refund" | "cancel"; txn: string }
  | { op: "state"; action: "expired" | "auto_renew_on" | "auto_renew_off" | "extend" | "reactivate" }
  | { op: "ignore"; why: string };

const iso = (ms?: number) => (ms ? new Date(ms).toISOString() : null);

export function periodOf(tx: Tx): string | null {
  if (tx.type === "Non-Consumable") return "lifetime";
  if (tx.type === "Consumable") return "consumable";
  if (!tx.purchaseDate || !tx.expiresDate) return null;
  if (tx.offerType === 1 && !(tx.price && tx.price > 0)) return null; // free trial length says nothing about the plan
  const days = (tx.expiresDate - tx.purchaseDate) / 86400000;
  if (days <= 10) return "week";
  if (days <= 40) return "month";
  if (days <= 100) return "3_months";
  if (days <= 200) return "6_months";
  return "year";
}

export function mapNotification(n: Notification, tx: Tx): Op {
  const id = tx.transactionId ?? "";
  const note = `asn-${n.notificationUUID ?? id}`;
  switch (n.notificationType) {
    case "SUBSCRIBED": {
      if (n.subtype === "RESUBSCRIBE") return { op: "purchase", kind: "purchase", txn: id };
      const free = tx.offerType === 1 && !(tx.price && tx.price > 0);
      return { op: "purchase", kind: free ? "trial_started" : "purchase", txn: id };
    }
    case "DID_RENEW": return { op: "purchase", kind: "renewal", txn: id };
    case "ONE_TIME_CHARGE": return { op: "purchase", kind: "purchase", txn: id };   // a consumable (credit pack) was bought
    case "REFUND": case "REVOKE": return { op: "purchase", kind: "refund", txn: id };
    case "REFUND_REVERSED": return { op: "state", action: "reactivate" };
    case "DID_CHANGE_RENEWAL_STATUS":
      return n.subtype === "AUTO_RENEW_DISABLED" ? { op: "state", action: "auto_renew_off" }
        : n.subtype === "AUTO_RENEW_ENABLED" ? { op: "state", action: "auto_renew_on" }
        : { op: "ignore", why: "renewal_status_subtype" };
    case "EXPIRED": case "GRACE_PERIOD_EXPIRED": return { op: "state", action: "expired" };
    case "RENEWAL_EXTENDED": return { op: "state", action: "extend" };
    default: return { op: "ignore", why: n.notificationType };
  }
}

export const toIso = iso;
