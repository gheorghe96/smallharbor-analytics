// Google Play Developer API access with a service account (JWT bearer flow). The key is a Supabase secret.
import type { Sub } from "./map.ts";

interface ServiceAccount { client_email: string; private_key: string; token_uri?: string }

const b64url = (b: ArrayBuffer | Uint8Array | string) => {
  const bytes = typeof b === "string" ? new TextEncoder().encode(b) : new Uint8Array(b);
  let s = ""; for (const x of bytes) s += String.fromCharCode(x);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
};

export async function signAssertion(sa: ServiceAccount, scope: string, nowSec: number): Promise<string> {
  const pem = sa.private_key.replace(/-----(BEGIN|END) PRIVATE KEY-----/g, "").replace(/\s+/g, "");
  const der = Uint8Array.from(atob(pem), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey("pkcs8", der, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"]);
  const head = b64url(JSON.stringify({ alg: "RS256", typ: "JWT" }));
  const body = b64url(JSON.stringify({
    iss: sa.client_email, scope, aud: sa.token_uri ?? "https://oauth2.googleapis.com/token", iat: nowSec, exp: nowSec + 3000,
  }));
  const sig = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(`${head}.${body}`));
  return `${head}.${body}.${b64url(sig)}`;
}

let cached: { token: string; until: number } | null = null;

export async function accessToken(saJson: string): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  if (cached && cached.until > now + 60) return cached.token;
  const sa = JSON.parse(saJson) as ServiceAccount;
  const assertion = await signAssertion(sa, "https://www.googleapis.com/auth/androidpublisher", now);
  const r = await fetch(sa.token_uri ?? "https://oauth2.googleapis.com/token", {
    method: "POST", headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion }),
  });
  if (!r.ok) throw new Error(`google_token_${r.status}`);
  const j = await r.json();
  cached = { token: j.access_token, until: now + (j.expires_in ?? 3000) };
  return cached.token;
}

/** purchases.subscriptionsv2.get */
export async function getSubscription(saJson: string, pkg: string, purchaseToken: string): Promise<Sub> {
  const token = await accessToken(saJson);
  const r = await fetch(
    `https://androidpublisher.googleapis.com/androidpublisher/v3/applications/${encodeURIComponent(pkg)}/purchases/subscriptionsv2/tokens/${encodeURIComponent(purchaseToken)}`,
    { headers: { authorization: `Bearer ${token}` } },
  );
  if (!r.ok) throw new Error(`google_api_${r.status}`);
  return await r.json() as Sub;
}

export interface InApp {
  purchaseState?: number;          // 0 purchased, 1 canceled, 2 pending
  orderId?: string; purchaseTimeMillis?: string; purchaseType?: number;   // 0 test, 1 promo, 2 rewarded
  acknowledgementState?: number; consumptionState?: number;
}

/** purchases.products.get: a one-time product (lifetime unlock). */
export async function getProduct(saJson: string, pkg: string, productId: string, purchaseToken: string): Promise<InApp> {
  const token = await accessToken(saJson);
  const r = await fetch(
    `https://androidpublisher.googleapis.com/androidpublisher/v3/applications/${encodeURIComponent(pkg)}/purchases/products/${encodeURIComponent(productId)}/tokens/${encodeURIComponent(purchaseToken)}`,
    { headers: { authorization: `Bearer ${token}` } },
  );
  if (!r.ok) throw new Error(`google_api_${r.status}`);
  return await r.json() as InApp;
}
