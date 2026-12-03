/**
 * Alerte « carte modifiée » envoyée aux iPhone par le service d'alertes d'Apple (APNs) : message vide, sujet = identifiant
 * du type de carte. L'iPhone redemande alors la liste des cartes changées puis la carte elle-même (service web).
 *
 * Deux façons de s'identifier auprès d'Apple :
 *  - certificat : le certificat « Pass Type ID » qui signe déjà les cartes (méthode documentée par Apple pour le Wallet),
 *    connexion TLS avec certificat client (Deno.createHttpClient) ;
 *  - jeton : clé APNs (.p8) de l'équipe, jeton ES256 renouvelé toutes les 50 minutes (si APNS_KEY_ID et APNS_KEY sont
 *    renseignés ; à n'utiliser que si Apple l'accepte pour ce type de carte).
 */
import { pemBlocks } from "./cms.ts";

export const APNS_HOST = "https://api.push.apple.com";

/** Résultat d'un envoi : envoyé, appareil à oublier (jeton refusé), échec passager (à refaire) ou refus. */
export type ApnsResult = "sent" | "gone" | "retry" | "failed";
export type Poster = (url: string, init: RequestInit) => Promise<{ status: number; text(): Promise<string> }>;

export async function sendPassUpdate(post: Poster, topic: string, token: string, authorization?: string): Promise<ApnsResult> {
  if (!/^[0-9A-Fa-f]{32,200}$/.test(token)) return "gone";
  try {
    const res = await post(`${APNS_HOST}/3/device/${token}`, {
      method: "POST",
      headers: { "apns-topic": topic, "content-type": "application/json", ...(authorization ? { authorization } : {}) },
      body: "{}",
    });
    if (res.status === 200) return "sent";
    const reason = await res.text().catch(() => "");
    if (res.status === 410 || (res.status === 400 && /BadDeviceToken/.test(reason))) return "gone";
    console.error("wallet: APNs a refusé l'alerte", res.status, reason.slice(0, 200));
    return res.status === 429 || res.status >= 500 ? "retry" : "failed";
  } catch (e) {
    console.error("wallet: APNs injoignable", e instanceof Error ? e.message : e);
    return "retry";
  }
}

const b64u = (b: Uint8Array) => btoa(String.fromCharCode(...b)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");

/** Jeton d'authentification APNs (JWT ES256), mis en cache 50 minutes (Apple : entre 20 et 60 minutes). */
export function apnsTokenAuth(keyId: string, teamId: string, p8: string, now = () => Date.now()) {
  let cached: { value: string; at: number } | null = null;
  let key: Promise<CryptoKey> | null = null;
  return async (): Promise<string> => {
    if (cached && now() - cached.at < 50 * 60 * 1000) return cached.value;
    key ??= (async () => {
      const der = pemBlocks(p8, "PRIVATE KEY")[0];
      if (!der) throw new Error("APNS_KEY : clé .p8 (PEM « PRIVATE KEY ») attendue");
      return await crypto.subtle.importKey("pkcs8", der, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
    })();
    const enc = new TextEncoder();
    const iat = Math.floor(now() / 1000);
    const input = b64u(enc.encode(JSON.stringify({ alg: "ES256", kid: keyId }))) + "." + b64u(enc.encode(JSON.stringify({ iss: teamId, iat })));
    const sig = new Uint8Array(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, await key, enc.encode(input)));
    cached = { value: "bearer " + input + "." + b64u(sig), at: now() };
    return cached.value;
  };
}
