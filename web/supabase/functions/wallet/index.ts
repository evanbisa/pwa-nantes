/**
 * Edge Function « wallet » (Supabase) : carte de fidélité FlashMiam dans Apple Wallet et Google Wallet (voir handler.ts).
 * À déployer sans vérification du jeton par Supabase (verify_jwt = false) : les iPhone appellent le service web d'Apple
 * sans jeton Supabase, et le client est authentifié ici (sa demande passe par public.wallet_request, en son nom).
 *
 * Secrets (Supabase › Edge Functions › Secrets) ; une partie absente ferme seulement le Wallet concerné :
 *   Apple  : APPLE_PASS_TYPE_ID (ex. pass.fr.flashmiam.fidelite), APPLE_TEAM_ID,
 *            APPLE_PASS_CERT (certificat « Pass Type ID », PEM), APPLE_PASS_KEY (sa clé privée, PEM non chiffré),
 *            APPLE_WWDR_CERT (certificat intermédiaire d'Apple « Worldwide Developer Relations » G4, PEM)
 *            APNS_KEY_ID et APNS_KEY (facultatifs) : clé APNs (.p8) si les alertes par certificat ne passent pas
 *   Google : GOOGLE_WALLET_ISSUER_ID, GOOGLE_WALLET_SA_KEY (fichier de clé JSON du compte de service, en entier)
 *   SITE_URL (facultatif) : adresse du site, par défaut https://flashmiam.fr
 * Ouverture aux clients : public.wallet_settings (apple_on, google_on), une fois les secrets en place.
 */
import { createClient } from "npm:@supabase/supabase-js@2.118.0";
import { type ApnsResult, apnsTokenAuth, sendPassUpdate } from "./apns.ts";
import type { PassData } from "./card.ts";
import { importRsaKey, pemBlocks } from "./cms.ts";
import { GoogleApi, type GoogleConfig } from "./google.ts";
import { type Deps, handle, RequestError, type Update } from "./handler.ts";
import type { AppleConfig } from "./pass.ts";

const env = (k: string) => (Deno.env.get(k) ?? "").trim();
const url = env("SUPABASE_URL");
const secretKey = (() => {
  try {
    const keys = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}");
    if (keys.default) return keys.default as string;
  } catch { /* ancien format */ }
  return env("SUPABASE_SERVICE_ROLE_KEY");
})();
const publicKey = (() => {
  try {
    const keys = JSON.parse(Deno.env.get("SUPABASE_PUBLISHABLE_KEYS") ?? "{}");
    if (keys.default) return keys.default as string;
  } catch { /* ancien format */ }
  return env("SUPABASE_ANON_KEY");
})();
const admin = createClient(url, secretKey, { auth: { persistSession: false, autoRefreshToken: false } });
const functionUrl = (env("WALLET_FUNCTION_URL") || `${url}/functions/v1/wallet`).replace(/\/+$/, "");
const siteUrl = (env("SITE_URL") || "https://flashmiam.fr").replace(/\/+$/, "");
const pem = (k: string) => env(k).replace(/\\n/g, "\n");

async function appleConfig(): Promise<{ cfg: AppleConfig; apns: ((t: string) => Promise<ApnsResult>) | null } | null> {
  const passTypeId = env("APPLE_PASS_TYPE_ID"), teamId = env("APPLE_TEAM_ID");
  const certPem = pem("APPLE_PASS_CERT"), keyPem = pem("APPLE_PASS_KEY"), wwdrPem = pem("APPLE_WWDR_CERT");
  if (!passTypeId || !teamId || !certPem || !keyPem || !wwdrPem) return null;
  const signerCert = pemBlocks(certPem, "CERTIFICATE")[0];
  const chain = pemBlocks(wwdrPem, "CERTIFICATE");
  if (!signerCert || !chain.length) throw new Error("APPLE_PASS_CERT ou APPLE_WWDR_CERT : certificat PEM attendu");
  const cfg: AppleConfig = { passTypeId, teamId, signerCert, chain, key: await importRsaKey(keyPem), webServiceURL: functionUrl, siteUrl };

  // Alertes de mise à jour : clé APNs si fournie, sinon le certificat de la carte (connexion TLS avec certificat client)
  let apns: ((t: string) => Promise<ApnsResult>) | null = null;
  if (env("APNS_KEY_ID") && env("APNS_KEY")) {
    const bearer = apnsTokenAuth(env("APNS_KEY_ID"), teamId, pem("APNS_KEY"));
    apns = async (t) => sendPassUpdate((u, init) => fetch(u, { ...init, signal: AbortSignal.timeout(10000) }), passTypeId, t, await bearer());
  } else if (typeof Deno.createHttpClient === "function") {
    try {
      const client = Deno.createHttpClient({ cert: certPem, key: keyPem, http2: true, http1: false });
      apns = (t) => sendPassUpdate((u, init) => fetch(u, { ...init, client, signal: AbortSignal.timeout(10000) } as RequestInit), passTypeId, t);
    } catch (e) {
      console.error("wallet: alertes Apple impossibles (certificat client)", e instanceof Error ? e.message : e);
    }
  } else console.error("wallet: alertes Apple impossibles ici (renseignez APNS_KEY_ID et APNS_KEY)");
  return { cfg, apns };
}

async function googleConfig(): Promise<GoogleConfig | null> {
  const issuerId = env("GOOGLE_WALLET_ISSUER_ID"), raw = env("GOOGLE_WALLET_SA_KEY");
  if (!issuerId || !raw) return null;
  if (!/^\d{5,25}$/.test(issuerId)) throw new Error("GOOGLE_WALLET_ISSUER_ID : nombre attendu");
  const sa = JSON.parse(raw) as { client_email?: string; private_key?: string };
  if (!sa.client_email || !sa.private_key) throw new Error("GOOGLE_WALLET_SA_KEY : fichier de clé JSON du compte de service attendu");
  return { issuerId, email: sa.client_email, key: await importRsaKey(sa.private_key), origins: [new URL(siteUrl).origin], siteUrl, functionUrl };
}

async function settle<T>(name: string, p: Promise<T>): Promise<T | null> {
  try {
    return await p;
  } catch (e) {
    console.error(`wallet: configuration ${name} invalide`, e instanceof Error ? e.message : e);
    return null;
  }
}
const [apple, google] = await Promise.all([settle("Apple", appleConfig()), settle("Google", googleConfig())]);

async function rpc<T>(fn: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await admin.rpc(fn, args);
  if (error) throw new Error(`${fn} : ${error.message}`);
  return data as T;
}

const deps: Deps = {
  functionUrl,
  apple: apple?.cfg ?? null,
  google,
  googleApi: google ? new GoogleApi(google, (u, init) => fetch(u, { ...init, signal: AbortSignal.timeout(10000) })) : null,
  apns: apple?.apns ?? null,
  async request(userToken, merchantId, kind) {
    const asUser = createClient(url, publicKey, {
      auth: { persistSession: false, autoRefreshToken: false },
      global: { headers: { Authorization: `Bearer ${userToken}` } },
    });
    const { data, error } = await asUser.rpc("wallet_request", { p_merchant_id: merchantId, p_kind: kind });
    if (error) {
      if (error.code === "PGRST301" || error.code === "PGRST303") throw new RequestError(401, "unauthenticated", "Reconnectez-vous à votre compte client.");
      if (error.code === "42501") throw new RequestError(403, "forbidden", "Réservé aux comptes clients.");
      if (error.code === "P0001" || error.code === "22023") throw new RequestError(409, "refused", error.message);
      throw new Error("wallet_request : " + error.message);
    }
    return data as { serial: string; link: string | null };
  },
  passData: (serial) => rpc<PassData | null>("wallet_pass_data", { p_serial: serial }),
  passByLink: (link) => rpc<string | null>("wallet_pass_by_link", { p_token: link }),
  register: (device, push, serial) => rpc<"created" | "exists">("wallet_register", { p_device: device, p_push: push, p_serial: serial }),
  unregister: (device, serial) => rpc<void>("wallet_unregister", { p_device: device, p_serial: serial }),
  async serials(device, since) {
    return await rpc<{ serials: string[]; last: string }>("wallet_serials", { p_device: device, p_since: since });
  },
  claimUpdates: (limit) => rpc<Update[]>("claim_wallet_updates", { p_limit: limit }),
  requeue: (serials) => rpc<void>("requeue_wallet_updates", { p_serials: serials }),
  forgetToken: (push) => rpc<void>("wallet_forget_token", { p_push: push }),
};

Deno.serve((req) => handle(req, deps));
