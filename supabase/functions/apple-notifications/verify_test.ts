// deno test --allow-all  (needs openssl on PATH). Builds a throw-away root/intermediate/leaf chain and checks the
// verifier accepts a correctly signed JWS and rejects everything else. Apple's real root is never involved.
import { assert, assertEquals, assertRejects } from "jsr:@std/assert@1";
import { SignJWT, importPKCS8 } from "npm:jose@5";
import { verifyJws, APPLE_ROOT_G3_SHA256 } from "./verify.ts";
import { mapNotification, periodOf } from "./map.ts";

const sh = async (cwd: string, cmd: string) => {
  const r = await new Deno.Command("sh", { args: ["-c", cmd], cwd, stderr: "null" }).output();
  assert(r.success, cmd);
  return new TextDecoder().decode(r.stdout);
};
const b64 = async (dir: string, f: string) => (await sh(dir, `openssl x509 -in ${f} -outform DER | base64 | tr -d '\\n'`)).trim();

async function chain() {
  const d = await Deno.makeTempDir();
  await sh(d, `
    openssl ecparam -name secp384r1 -genkey -noout -out root.key
    openssl req -x509 -new -key root.key -sha384 -days 30 -subj "/CN=Test Root" -out root.pem
    openssl ecparam -name prime256v1 -genkey -noout -out int.key
    openssl req -new -key int.key -subj "/CN=Test Int" -out int.csr
    printf "basicConstraints=critical,CA:TRUE\\n" > ca.ext
    openssl x509 -req -in int.csr -CA root.pem -CAkey root.key -CAcreateserial -sha384 -days 30 -extfile ca.ext -out int.pem
    openssl ecparam -name prime256v1 -genkey -noout -out leaf.key
    openssl req -new -key leaf.key -subj "/CN=Test Leaf" -out leaf.csr
    openssl x509 -req -in leaf.csr -CA int.pem -CAkey int.key -CAcreateserial -sha256 -days 30 -out leaf.pem
    openssl pkcs8 -topk8 -nocrypt -in leaf.key -out leaf.p8`);
  const rootFp = (await sh(d, `openssl x509 -in root.pem -outform DER | openssl dgst -sha256 -hex`)).trim().split(" ").pop()!;
  const x5c = [await b64(d, "leaf.pem"), await b64(d, "int.pem"), await b64(d, "root.pem")];
  const key = await importPKCS8(await Deno.readTextFile(`${d}/leaf.p8`), "ES256");
  const sign = (payload: Record<string, unknown>, h: Record<string, unknown> = {}) =>
    new SignJWT(payload).setProtectedHeader({ alg: "ES256", x5c, ...h }).sign(key);
  return { rootFp, x5c, sign };
}

Deno.test("accepts a correctly signed JWS", async () => {
  const c = await chain();
  const jws = await c.sign({ notificationType: "DID_RENEW" });
  assertEquals((await verifyJws<any>(jws, c.rootFp)).notificationType, "DID_RENEW");
});
Deno.test("rejects an untrusted root (the real Apple root is pinned by default)", async () => {
  const c = await chain();
  const jws = await c.sign({ a: 1 });
  await assertRejects(() => verifyJws(jws, APPLE_ROOT_G3_SHA256), Error, "untrusted_root");
});
Deno.test("rejects a tampered payload", async () => {
  const c = await chain();
  const [h, p, s] = (await c.sign({ notificationType: "REFUND" })).split(".");
  const fake = btoa(JSON.stringify({ notificationType: "SUBSCRIBED" })).replace(/=+$/, "").replace(/\+/g, "-").replace(/\//g, "_");
  await assertRejects(() => verifyJws(`${h}.${fake}.${s}`, c.rootFp));
});
Deno.test("rejects a JWS signed by a key that is not the leaf", async () => {
  const c = await chain(); const other = await chain();
  // header says our chain, signature is from another leaf
  const stolen = (await other.sign({ x: 1 })).split(".");
  const mine = (await c.sign({ x: 1 })).split(".");
  await assertRejects(() => verifyJws(`${mine[0]}.${mine[1]}.${stolen[2]}`, c.rootFp));
});
Deno.test("rejects an expired chain", async () => {
  const c = await chain();
  const jws = await c.sign({ a: 1 });
  await assertRejects(() => verifyJws(jws, c.rootFp, new Date(Date.now() + 90 * 86400000)), Error, "bad_chain");
});
Deno.test("rejects missing x5c / wrong alg", async () => {
  const c = await chain();
  const noX5c = await new SignJWT({ a: 1 }).setProtectedHeader({ alg: "HS256" }).sign(new Uint8Array(32));
  await assertRejects(() => verifyJws(noX5c, c.rootFp), Error, "bad_alg");
});

Deno.test("notification mapping", () => {
  const tx = { transactionId: "2", offerType: 1, price: 0 };
  assertEquals(mapNotification({ notificationType: "SUBSCRIBED", subtype: "INITIAL_BUY" }, tx), { op: "purchase", kind: "trial_started", txn: "2" });
  assertEquals(mapNotification({ notificationType: "SUBSCRIBED", subtype: "INITIAL_BUY" }, { transactionId: "3", price: 4990 }), { op: "purchase", kind: "purchase", txn: "3" });
  assertEquals(mapNotification({ notificationType: "SUBSCRIBED", subtype: "RESUBSCRIBE" }, tx), { op: "purchase", kind: "purchase", txn: "2" });
  assertEquals(mapNotification({ notificationType: "DID_RENEW" }, tx).op, "purchase");
  assertEquals(mapNotification({ notificationType: "REFUND" }, tx), { op: "purchase", kind: "refund", txn: "2" });
  assertEquals(mapNotification({ notificationType: "DID_CHANGE_RENEWAL_STATUS", subtype: "AUTO_RENEW_DISABLED" }, tx), { op: "state", action: "auto_renew_off" });
  assertEquals(mapNotification({ notificationType: "DID_CHANGE_RENEWAL_STATUS", subtype: "AUTO_RENEW_ENABLED" }, tx), { op: "state", action: "auto_renew_on" });
  assertEquals(mapNotification({ notificationType: "EXPIRED", subtype: "VOLUNTARY" }, tx), { op: "state", action: "expired" });
  assertEquals(mapNotification({ notificationType: "DID_FAIL_TO_RENEW" }, tx).op, "ignore");
  const day = 86400000, t0 = 1_700_000_000_000;
  assertEquals(periodOf({ purchaseDate: t0, expiresDate: t0 + 30 * day, price: 4990 }), "month");
  assertEquals(periodOf({ purchaseDate: t0, expiresDate: t0 + 365 * day, price: 1 }), "year");
  assertEquals(periodOf({ purchaseDate: t0, expiresDate: t0 + 3 * day, offerType: 1, price: 0 }), null);
  assertEquals(periodOf({ type: "Non-Consumable" }), "lifetime");
});
