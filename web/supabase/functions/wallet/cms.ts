/**
 * Signature d'une carte Apple Wallet : PKCS #7 (CMS, RFC 5652) « détachée » du fichier manifest.json, signée avec la
 * clé du certificat « Pass Type ID » et accompagnée du certificat intermédiaire d'Apple (WWDR). Sans dépendance :
 * encodage DER écrit ici, RSA (PKCS #1 v1.5, SHA-256) par WebCrypto. Vérifiable avec
 *   openssl cms -verify -binary -inform DER -in signature -content manifest.json -CAfile …
 */
import { type Bytes, concat } from "./zip.ts";

// ----- Encodage DER -----
function len(n: number): Bytes {
  if (n < 0x80) return Uint8Array.of(n);
  const b: number[] = [];
  while (n > 0) { b.unshift(n & 0xff); n = Math.floor(n / 256); }
  return Uint8Array.of(0x80 | b.length, ...b);
}
export const tlv = (tag: number, ...content: Uint8Array[]): Bytes => { const c = concat(content); return concat([Uint8Array.of(tag), len(c.length), c]); };
const seq = (...c: Uint8Array[]) => tlv(0x30, ...c);
const set = (...c: Uint8Array[]) => tlv(0x31, ...c);
const NULL = Uint8Array.of(0x05, 0x00);
const int = (n: number) => tlv(0x02, Uint8Array.of(n));
const octets = (b: Uint8Array) => tlv(0x04, b);

export function oid(dotted: string): Bytes {
  const parts = dotted.split(".").map(Number);
  const out: number[] = [parts[0] * 40 + parts[1]];
  for (const p of parts.slice(2)) {
    const b: number[] = [p & 0x7f];
    let v = Math.floor(p / 128);
    while (v > 0) { b.unshift((v & 0x7f) | 0x80); v = Math.floor(v / 128); }
    out.push(...b);
  }
  return tlv(0x06, Uint8Array.from(out));
}

function utcTime(d: Date): Bytes {
  const p = (n: number) => String(n).padStart(2, "0");
  const s = p(d.getUTCFullYear() % 100) + p(d.getUTCMonth() + 1) + p(d.getUTCDate()) + p(d.getUTCHours()) + p(d.getUTCMinutes()) + p(d.getUTCSeconds()) + "Z";
  return tlv(0x17, new TextEncoder().encode(s));
}

/** Tri des éléments d'un SET OF selon leur encodage (règle DER). */
function derSort(items: Uint8Array[]): Uint8Array[] {
  return [...items].sort((a, b) => {
    for (let i = 0; i < Math.min(a.length, b.length); i++) if (a[i] !== b[i]) return a[i] - b[i];
    return a.length - b.length;
  });
}

// ----- Lecture DER (certificats) -----
export interface Node { tag: number; start: number; end: number; header: number }
export function read(buf: Uint8Array, at: number): Node {
  const tag = buf[at];
  let l = buf[at + 1], h = 2;
  if (l & 0x80) {
    const n = l & 0x7f;
    if (n < 1 || n > 4) throw new Error("DER : longueur invalide");
    l = 0;
    for (let i = 0; i < n; i++) l = l * 256 + buf[at + 2 + i];
    h = 2 + n;
  }
  if (at + h + l > buf.length) throw new Error("DER : données tronquées");
  return { tag, start: at, end: at + h + l, header: h };
}
export function children(buf: Uint8Array, node: Node): Node[] {
  const out: Node[] = [];
  for (let at = node.start + node.header; at < node.end;) { const c = read(buf, at); out.push(c); at = c.end; }
  return out;
}

/** Émetteur et numéro de série d'un certificat X.509 (DER brut, recopié tel quel dans la signature). */
export function issuerAndSerial(cert: Uint8Array): { issuer: Uint8Array; serial: Uint8Array } {
  const root = read(cert, 0);
  if (root.tag !== 0x30) throw new Error("Certificat invalide");
  const tbs = children(cert, root)[0];
  let f = children(cert, tbs);
  if (f[0].tag === 0xa0) f = f.slice(1);   // version explicite [0]
  const serial = f[0], issuer = f[2];
  if (serial.tag !== 0x02 || issuer.tag !== 0x30) throw new Error("Certificat invalide");
  return { serial: cert.slice(serial.start, serial.end), issuer: cert.slice(issuer.start, issuer.end) };
}

// ----- PEM -----
export function pemBlocks(pem: string, label: string): Bytes[] {
  const re = new RegExp(`-----BEGIN ${label}-----([\\s\\S]*?)-----END ${label}-----`, "g");
  return [...pem.replace(/\\n/g, "\n").matchAll(re)].map((m) => Uint8Array.from(atob(m[1].replace(/\s+/g, "")), (c) => c.charCodeAt(0)));
}

/** Clé privée RSA (PEM PKCS #8 « PRIVATE KEY » ou PKCS #1 « RSA PRIVATE KEY ») → clé de signature WebCrypto. */
export async function importRsaKey(pem: string): Promise<CryptoKey> {
  let pkcs8 = pemBlocks(pem, "PRIVATE KEY")[0];
  if (!pkcs8) {
    const pkcs1 = pemBlocks(pem, "RSA PRIVATE KEY")[0];
    if (!pkcs1) throw new Error("Clé privée introuvable (PEM non chiffré attendu)");
    pkcs8 = seq(int(0), seq(oid("1.2.840.113549.1.1.1"), NULL), octets(pkcs1));
  }
  return await crypto.subtle.importKey("pkcs8", pkcs8, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"]);
}

/**
 * Signature PKCS #7 détachée de `content` : SignedData avec attributs signés (type, date de signature, empreinte),
 * certificat du signataire puis certificats intermédiaires.
 */
export async function signDetached(content: Bytes, signerCert: Uint8Array, chain: Uint8Array[], key: CryptoKey, now = new Date()): Promise<Bytes> {
  const SHA256 = seq(oid("2.16.840.1.101.3.4.2.1"), NULL);
  const DATA = oid("1.2.840.113549.1.7.1");
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", content));
  const attrs = derSort([
    seq(oid("1.2.840.113549.1.9.3"), set(DATA)),              // contentType
    seq(oid("1.2.840.113549.1.9.5"), set(utcTime(now))),      // signingTime
    seq(oid("1.2.840.113549.1.9.4"), set(octets(digest))),    // messageDigest
  ]);
  const signedAttrs = set(...attrs);                          // ce qui est signé : le SET, étiquette 0x31
  const signature = new Uint8Array(await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, signedAttrs));
  const { issuer, serial } = issuerAndSerial(signerCert);
  const signerInfo = seq(
    int(1),
    seq(issuer, serial),
    SHA256,
    tlv(0xa0, ...attrs),                                      // [0] IMPLICIT dans la structure
    seq(oid("1.2.840.113549.1.1.1"), NULL),                   // rsaEncryption
    octets(signature),
  );
  const signedData = seq(
    int(1),
    set(SHA256),
    seq(DATA),                                                // contenu détaché : pas d'eContent
    tlv(0xa0, signerCert, ...chain),                          // [0] IMPLICIT certificats
    set(signerInfo),
  );
  return seq(oid("1.2.840.113549.1.7.2"), tlv(0xa0, signedData));
}
