/**
 * Carte de fidélité Google Wallet : une « classe » par restaurant (nom, couleur, logo) et un « objet » par client
 * (solde, QR code), créés et mis à jour par l'API Google Wallet avec un compte de service, puis proposés au client par un
 * lien « Ajouter à Google Wallet » (jeton JWT signé, qui ne contient que la référence de la carte).
 * Documentation : developers.google.com/wallet (Loyalty cards, REST API, JWT « savetowallet »).
 */
import { appLink, availableText, colorsOf, expiryDate, formatCode, howText, type PassData, privacyText, rewardsText, statusOf,
  unitWord } from "./card.ts";

export const WALLET_API = "https://walletobjects.googleapis.com/walletobjects/v1";
export const TOKEN_URL = "https://oauth2.googleapis.com/token";
export const SCOPE = "https://www.googleapis.com/auth/wallet_object.issuer";

export interface GoogleConfig {
  issuerId: string;
  /** Compte de service Google Cloud (adresse) et sa clé privée RSA (PEM). */
  email: string;
  key: CryptoKey;
  /** Sites autorisés à afficher le bouton « Ajouter à Google Wallet ». */
  origins: string[];
  siteUrl: string;
  /** Adresse publique de la fonction « wallet » (images de la bande). */
  functionUrl: string;
}

export const classId = (cfg: Pick<GoogleConfig, "issuerId">, merchantId: string) => `${cfg.issuerId}.m${merchantId.replace(/-/g, "")}`;
export const objectId = (cfg: Pick<GoogleConfig, "issuerId">, serial: string) => `${cfg.issuerId}.p${serial}`;

const fr = (value: string) => ({ defaultValue: { language: "fr-FR", value } });

/** Adresse de l'image de la bande : décrite entièrement dans l'adresse (aucune donnée personnelle, mise en cache par Google). */
export function stripUrl(functionUrl: string, d: PassData): string {
  const { bgHex } = colorsOf(d.card);
  const q = new URLSearchParams({
    c: d.card.color === "custom" ? bgHex.slice(1) : d.card.color, u: d.card.unit, g: String(d.card.goal), b: String(d.balance),
    m: d.card.rewards.map((r) => r.at).join("."),
  });
  if (d.card.stamp && d.card.stamp !== "icon") q.set("s", d.card.stamp);
  if (d.card.shape === "square") q.set("h", "square");
  if (d.card.layout === "bar") q.set("l", "bar");
  return `${functionUrl}/strip.png?${q}`;
}

export function loyaltyClass(d: PassData, cfg: GoogleConfig) {
  return {
    id: classId(cfg, d.merchant.id),
    issuerName: d.merchant.name.slice(0, 40),
    programName: d.card.name,
    programLogo: { sourceUri: { uri: `${cfg.siteUrl.replace(/\/+$/, "")}/icon-1024.png` }, contentDescription: fr("Logo FlashMiam") },
    hexBackgroundColor: colorsOf(d.card).bgHex,
    countryCode: "FR",
    reviewStatus: "UNDER_REVIEW",
    multipleDevicesAndHoldersAllowedStatus: "ONE_USER_ALL_DEVICES",
  };
}

export function loyaltyObject(d: PassData, cfg: GoogleConfig) {
  const c = d.card;
  const units = unitWord(c.unit, 2);
  const status = statusOf(d);
  const modules: { id: string; header: string; body: string }[] = [];
  if (status) modules.push({ id: "status", header: status.label, body: status.value });
  if (d.available.length) modules.push({ id: "available", header: d.available.length > 1 ? "Récompenses à demander en caisse" : "Récompense à demander en caisse", body: availableText(d) });
  if (d.next && c.active && d.merchant.published) {
    modules.push({ id: "next", header: "Prochaine récompense", body: `${d.next.label} : encore ${d.next.remaining} ${unitWord(c.unit, d.next.remaining)}` });
  }
  const until = expiryDate(d);
  if (until && !status) modules.push({ id: "expires", header: "Remise à zéro", body: `Vos ${units} seront remis à zéro le ${until} : passez avant pour les garder.` });
  modules.push({ id: "how", header: "Comment ça marche", body: howText(d) });
  modules.push({ id: "rewards", header: "Récompenses", body: rewardsText(c) });
  if (c.terms.trim()) modules.push({ id: "terms", header: "Conditions du restaurant", body: c.terms.trim() });
  if (d.merchant.address) modules.push({ id: "address", header: "Adresse", body: d.merchant.address });
  modules.push({ id: "privacy", header: "Vos données", body: privacyText(c.unit) });
  return {
    id: objectId(cfg, d.serial),
    classId: classId(cfg, d.merchant.id),
    state: "ACTIVE",
    loyaltyPoints: { label: units[0].toUpperCase() + units.slice(1), balance: { string: `${d.balance} / ${c.goal}` } },
    barcode: { type: "QR_CODE", value: d.code, alternateText: formatCode(d.code) },
    heroImage: { sourceUri: { uri: stripUrl(cfg.functionUrl, d) }, contentDescription: fr(`${d.balance} ${unitWord(c.unit, d.balance)} sur ${c.goal}`) },
    textModulesData: modules,
    linksModuleData: { uris: [{ id: "app", uri: appLink(cfg.siteUrl, d.merchant.id), description: "Ouvrir la carte dans FlashMiam" }] },
    ...(typeof d.merchant.lat === "number" && typeof d.merchant.lng === "number" && !status
      ? { locations: [{ latitude: d.merchant.lat, longitude: d.merchant.lng }] } : {}),
  };
}

// ----- JWT RS256 -----
const enc = new TextEncoder();
const b64u = (b: Uint8Array) => {
  let s = "";
  for (let i = 0; i < b.length; i += 0x8000) s += String.fromCharCode(...b.subarray(i, i + 0x8000));
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
};
export async function signJwt(claims: Record<string, unknown>, key: CryptoKey): Promise<string> {
  const input = b64u(enc.encode(JSON.stringify({ alg: "RS256", typ: "JWT" }))) + "." + b64u(enc.encode(JSON.stringify(claims)));
  return input + "." + b64u(new Uint8Array(await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, enc.encode(input))));
}

/** Lien « Ajouter à Google Wallet » : la carte doit déjà exister chez Google (voir GoogleApi.upsert). */
export async function saveUrl(d: PassData, cfg: GoogleConfig, now = Date.now()): Promise<string> {
  const jwt = await signJwt({
    iss: cfg.email, aud: "google", typ: "savetowallet", iat: Math.floor(now / 1000), origins: cfg.origins,
    payload: { loyaltyObjects: [{ id: objectId(cfg, d.serial), classId: classId(cfg, d.merchant.id) }] },
  }, cfg.key);
  return `https://pay.google.com/gp/v/save/${jwt}`;
}

export type Fetcher = (url: string, init: RequestInit) => Promise<Response>;

export class GoogleError extends Error {
  constructor(readonly status: number, message: string) { super(message); }
}

/** API Google Wallet (jeton d'accès du compte de service, mis en cache 50 minutes). */
export class GoogleApi {
  private token: { value: string; at: number } | null = null;
  constructor(private cfg: GoogleConfig, private fetcher: Fetcher, private now = () => Date.now()) {}

  private async accessToken(): Promise<string> {
    if (this.token && this.now() - this.token.at < 50 * 60 * 1000) return this.token.value;
    const iat = Math.floor(this.now() / 1000);
    const assertion = await signJwt({ iss: this.cfg.email, scope: SCOPE, aud: TOKEN_URL, iat, exp: iat + 3600 }, this.cfg.key);
    const res = await this.fetcher(TOKEN_URL, {
      method: "POST",
      headers: { "Content-Type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams({ grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion }).toString(),
    });
    const body = await res.json().catch(() => ({}));
    if (!res.ok || typeof body.access_token !== "string") throw new GoogleError(res.status, "Google : jeton d'accès refusé");
    this.token = { value: body.access_token, at: this.now() };
    return this.token.value;
  }

  private async call(method: string, path: string, body?: unknown): Promise<Response> {
    return await this.fetcher(`${WALLET_API}/${path}`, {
      method,
      headers: { Authorization: `Bearer ${await this.accessToken()}`, "Content-Type": "application/json" },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
  }

  /** Crée la classe ou l'objet, ou le met à jour s'il existe déjà. */
  async upsert(kind: "loyaltyClass" | "loyaltyObject", resource: { id: string }): Promise<void> {
    const created = await this.call("POST", kind, resource);
    if (created.ok) return;
    await created.body?.cancel();
    if (created.status !== 409) throw new GoogleError(created.status, `Google : ${kind} refusé (${created.status})`);
    await this.update(kind, resource);
  }

  /** Met à jour une classe ou un objet existant (créé s'il n'existe pas encore). */
  async update(kind: "loyaltyClass" | "loyaltyObject", resource: { id: string }): Promise<void> {
    const res = await this.call("PATCH", `${kind}/${encodeURIComponent(resource.id)}`, resource);
    if (res.ok) { await res.body?.cancel(); return; }
    await res.body?.cancel();
    if (res.status === 404) {
      const created = await this.call("POST", kind, resource);
      await created.body?.cancel();
      if (created.ok) return;
      throw new GoogleError(created.status, `Google : ${kind} refusé (${created.status})`);
    }
    throw new GoogleError(res.status, `Google : mise à jour ${kind} refusée (${res.status})`);
  }
}
