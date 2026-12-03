// Données et outils communs aux tests de la fonction « wallet » (pas de test ici).
import { assertEquals } from "jsr:@std/assert@1";
import type { PassData } from "./card.ts";
import { oid, tlv } from "./cms.ts";
import type { AppleConfig } from "./pass.ts";
import { type Bytes, crc32 } from "./zip.ts";

export function samplePass(over: Partial<PassData> = {}, card: Partial<PassData["card"]> = {}): PassData {
  return {
    serial: "0123456789abcdef0123456789abcdef",
    code: "ABCDE0123456789FGHJK",
    auth_token: "a".repeat(40),
    apple: true,
    google: false,
    changed_at: Date.UTC(2026, 11, 2, 10, 0, 0),
    merchant: { id: "11111111-2222-4333-8444-555555555555", name: "Le Bon Burger", address: "3 rue de la Paix, Nantes", lat: 47.21, lng: -1.55, published: true },
    card: {
      name: "Carte fidélité", unit: "visit", per_visit: 1, per_euro: 0, rewards: [{ at: 5, label: "Un café offert" }, { at: 10, label: "Un menu offert" }],
      goal: 10, welcome: 0, daily_limit: true, reward_days: 90, color: "ink", icon: "⭐", terms: "", active: true, paused: false, ...card,
    },
    balance: 3,
    visits: 3,
    rewards_earned: 0,
    next: { at: 5, label: "Un café offert", level: 1, remaining: 2 },
    available: [],
    ...over,
  };
}

/** Faux certificat X.509 : seuls le numéro de série et l'émetteur sont lus par la signature. */
export function fakeCert(serial = 0x0123): Uint8Array {
  const issuer = tlv(0x30, tlv(0x31, tlv(0x30, oid("2.5.4.3"), tlv(0x0c, new TextEncoder().encode("Autorité de test")))));
  const tbs = tlv(0x30, tlv(0xa0, tlv(0x02, Uint8Array.of(2))), tlv(0x02, Uint8Array.of(serial >> 8, serial & 0xff)),
    tlv(0x30, oid("1.2.840.113549.1.1.11"), Uint8Array.of(5, 0)), issuer);
  return tlv(0x30, tbs, tlv(0x30, oid("1.2.840.113549.1.1.11"), Uint8Array.of(5, 0)), tlv(0x03, Uint8Array.of(0, 1, 2, 3)));
}
export async function rsaKeys() {
  return await crypto.subtle.generateKey({ name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: Uint8Array.of(1, 0, 1), hash: "SHA-256" }, true, ["sign", "verify"]) as CryptoKeyPair;
}
export async function appleConfig(): Promise<{ cfg: AppleConfig; keys: CryptoKeyPair }> {
  const keys = await rsaKeys();
  return {
    keys,
    cfg: {
      passTypeId: "pass.fr.flashmiam.test", teamId: "ABCDE12345", signerCert: fakeCert(), chain: [fakeCert(0x0456)], key: keys.privateKey,
      webServiceURL: "https://exemple.supabase.co/functions/v1/wallet", siteUrl: "https://flashmiam.fr",
    },
  };
}

/** Lecture d'une archive ZIP « stockée » (en-têtes locaux), avec contrôle du CRC. */
export function unzip(data: Bytes): Record<string, Bytes> {
  const v = new DataView(data.buffer, data.byteOffset, data.byteLength);
  const out: Record<string, Bytes> = {};
  let at = 0;
  while (v.getUint32(at, true) === 0x04034b50) {
    const crc = v.getUint32(at + 14, true), size = v.getUint32(at + 18, true), nameLen = v.getUint16(at + 26, true), extra = v.getUint16(at + 28, true);
    const name = new TextDecoder().decode(data.subarray(at + 30, at + 30 + nameLen));
    const body = data.subarray(at + 30 + nameLen + extra, at + 30 + nameLen + extra + size);
    assertEquals(crc32(body), crc, `CRC de ${name}`);
    out[name] = body;
    at += 30 + nameLen + extra + size;
  }
  assertEquals(v.getUint32(data.length - 22, true), 0x06054b50, "fin du répertoire central");
  assertEquals(v.getUint16(data.length - 22 + 10, true), Object.keys(out).length);
  return out;
}

