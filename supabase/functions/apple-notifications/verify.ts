// Verifies an App Store signed JWS (ES256): the x5c chain in the header must run leaf -> intermediate -> Apple Root CA G3
// (pinned by SHA-256 fingerprint), every certificate must be valid now and signed by the next one, and the JWS signature
// must verify with the leaf key. Nothing in the payload is trusted before this passes.
import { compactVerify, decodeProtectedHeader, importX509 } from "npm:jose@5";
import { X509Certificate } from "npm:@peculiar/x509@1";

/** SHA-256 of "Apple Root CA - G3" (https://www.apple.com/certificateauthority/). */
export const APPLE_ROOT_G3_SHA256 = "63343abfb89a6a03ebb57e9b3f5fa7be7c4f5c756f3017b3a8c488c3653e9179";

const hex = (buf: ArrayBuffer) => [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, "0")).join("");
const pem = (b64: string) => `-----BEGIN CERTIFICATE-----\n${b64.match(/.{1,64}/g)!.join("\n")}\n-----END CERTIFICATE-----`;

async function verifyInner<T>(
  jws: string, rootSha256: string = APPLE_ROOT_G3_SHA256, now: Date = new Date(),
): Promise<T> {
  const header = decodeProtectedHeader(jws);
  if (header.alg !== "ES256") throw new Error("bad_alg");
  const x5c = header.x5c;
  if (!Array.isArray(x5c) || x5c.length < 2 || x5c.length > 4) throw new Error("bad_x5c");
  const certs = x5c.map((c) => new X509Certificate(c));

  const root = certs[certs.length - 1];
  if (hex(await crypto.subtle.digest("SHA-256", root.rawData)) !== rootSha256.toLowerCase()) throw new Error("untrusted_root");
  for (let i = 0; i < certs.length; i++) {
    const issuer = certs[Math.min(i + 1, certs.length - 1)]; // the root signs itself
    if (!(await certs[i].verify({ date: now, publicKey: issuer.publicKey }))) throw new Error("bad_chain");
  }

  const key = await importX509(pem(x5c[0]), "ES256");
  const { payload } = await compactVerify(jws, key);
  return JSON.parse(new TextDecoder().decode(payload)) as T;
}

const KNOWN = ["bad_alg", "bad_x5c", "untrusted_root", "bad_chain"];
/** Any problem with the token itself is reported as one of the known rejections (never as a server error). */
export async function verifyJws<T = Record<string, unknown>>(
  jws: string, rootSha256: string = APPLE_ROOT_G3_SHA256, now: Date = new Date(),
): Promise<T> {
  try {
    return await verifyInner<T>(jws, rootSha256, now);
  } catch (e) {
    const m = String((e as Error)?.message ?? e);
    throw new Error(KNOWN.includes(m) ? m : "bad_jws");
  }
}
