/**
 * Fonction serveur « wallet » : carte de fidélité FlashMiam dans Apple Wallet et Google Wallet.
 *
 * Depuis le site (client connecté, en-tête Authorization) :
 *   POST { action: "apple", merchant_id }   → 200 { url }  lien de téléchargement de la carte (10 minutes)
 *   POST { action: "google", merchant_id }  → 200 { url }  lien « Ajouter à Google Wallet »
 * Sans authentification :
 *   POST { action: "sync" }                 → met à jour les cartes modifiées (alertes Apple, API Google) : seulement
 *                                             celles que la base a mises en file (public.wallet_updates)
 *   GET  /pass/<lien>                       → la carte Apple signée (.pkpass) ; lien à usage limité créé ci-dessus
 *   GET  /strip.png?c=&u=&g=&b=&m=          → image de la bande (Google), décrite entièrement dans l'adresse
 * Service web d'Apple (appelé par les iPhone, authentification « ApplePass <jeton de la carte> ») :
 *   POST/DELETE /v1/devices/<appareil>/registrations/<type>/<série>   inscription / désinscription d'un appareil
 *   GET  /v1/devices/<appareil>/registrations/<type>?passesUpdatedSince=<repère>   cartes modifiées
 *   GET  /v1/passes/<type>/<série>                                    dernière version de la carte
 *   POST /v1/log                                                      journal d'erreurs de l'iPhone
 */
import { corsHeaders } from "../_shared/cors.ts";
import type { ApnsResult } from "./apns.ts";
import { fgFor } from "../_shared/card-colors.ts";
import { COLORS, type PassData } from "./card.ts";
import { type GoogleConfig, loyaltyClass, loyaltyObject, saveUrl } from "./google.ts";
import { type AppleConfig, buildPkpass } from "./pass.ts";
import { drawStrip, hexToRgb, STAMPS, STRIP } from "./png.ts";

export class RequestError extends Error {
  constructor(readonly status: number, readonly code: string, message: string) { super(message); }
}

export interface Update { serial: string; google: boolean; tokens: string[] }
export interface Deps {
  /** Adresse publique de la fonction (https://…/functions/v1/wallet), sans « / » final. */
  functionUrl: string;
  apple: AppleConfig | null;
  google: GoogleConfig | null;
  googleApi: { upsert(kind: "loyaltyClass" | "loyaltyObject", r: { id: string }): Promise<void>; update(kind: "loyaltyClass" | "loyaltyObject", r: { id: string }): Promise<void> } | null;
  /** Alerte APNs « carte modifiée » vers un appareil (null : alertes non configurées). */
  apns: ((pushToken: string) => Promise<ApnsResult>) | null;
  /** public.wallet_request, au nom du client (lève RequestError). */
  request(userToken: string, merchantId: string, kind: "apple" | "google"): Promise<{ serial: string; link: string | null }>;
  passData(serial: string): Promise<PassData | null>;
  passByLink(link: string): Promise<string | null>;
  register(device: string, pushToken: string, serial: string): Promise<"created" | "exists">;
  unregister(device: string, serial: string): Promise<void>;
  serials(device: string, since: number | null): Promise<{ serials: string[]; last: string }>;
  claimUpdates(limit: number): Promise<Update[]>;
  requeue(serials: string[]): Promise<void>;
  forgetToken(pushToken: string): Promise<void>;
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const SERIAL = /^[0-9a-f]{32}$/;
const DEVICE = /^[A-Za-z0-9._-]{1,128}$/;
const PUSH = /^[0-9A-Fa-f]{32,200}$/;
const LINK = /^[0-9a-f]{32}$/;

/** Comparaison à durée constante (jeton de la carte). */
export function sameToken(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let x = 0;
  for (let i = 0; i < a.length; i++) x |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return x === 0;
}

/** Paramètres de l'image de la bande : refusés s'ils ne décrivent pas une carte possible. */
export function stripParams(q: URLSearchParams) {
  const c = q.get("c") ?? "", u = q.get("u") ?? "";
  const g = Number(q.get("g")), b = Number(q.get("b"));
  const m = (q.get("m") ?? "").split(".").map(Number);
  // Couleur de la liste, ou couleur libre (6 chiffres hexadécimaux, lisible : texte blanc ou encre)
  const colors = Object.hasOwn(COLORS, c) ? COLORS[c] : /^[0-9a-f]{6}$/.test(c) && fgFor("#" + c) ? { bg: "#" + c, fg: fgFor("#" + c)! } : null;
  if (!colors || (u !== "visit" && u !== "point")) return null;
  if (!Number.isInteger(g) || g < 2 || g > (u === "visit" ? 50 : 10000) || !Number.isInteger(b) || b < 0 || b > g) return null;
  if (m.length < 1 || m.length > 4 || m.some((x, i) => !Number.isInteger(x) || x < 1 || (i > 0 && x <= m[i - 1])) || m[m.length - 1] !== g) return null;
  const st = q.get("s") ?? "icon", sh = q.get("h") ?? "round", l = q.get("l") ?? "stamps";
  if (!(STAMPS as readonly string[]).includes(st) || (sh !== "round" && sh !== "square") || (l !== "stamps" && l !== "bar")) return null;
  return {
    bg: hexToRgb(colors.bg), fg: hexToRgb(colors.fg), unit: u as "visit" | "point", balance: b, goal: g, marks: m,
    stamp: st as (typeof STAMPS)[number], shape: sh as "round" | "square", bar: l === "bar",
  };
}

const PAGE = (title: string, text: string) =>
  `<!doctype html><html lang="fr"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">` +
  `<title>${title}</title><body style="font:17px/1.45 -apple-system,system-ui,sans-serif;margin:0;padding:40px 24px;color:#16213a;background:#fff">` +
  `<h1 style="font-size:22px;margin:0 0 8px">${title}</h1><p style="margin:0;color:#4b5563">${text}</p></body></html>`;

export async function handle(req: Request, deps: Deps): Promise<Response> {
  const url = new URL(req.url);
  const path = url.pathname.replace(/^.*?\/wallet(?=\/|$)/, "").replace(/\/+$/, "");

  if (path.startsWith("/v1/")) return await appleService(req, path.slice(3), deps);
  if (req.method === "GET" && path.startsWith("/pass/")) return await download(path.slice(6), deps);
  if (req.method === "GET" && path === "/strip.png") return await strip(url.searchParams);
  if (path !== "") return new Response("Introuvable", { status: 404 });
  return await api(req, deps);
}

// ----- Site : demandes du client, mises à jour -----
async function api(req: Request, deps: Deps): Promise<Response> {
  const cors = corsHeaders(req.headers.get("Origin"));
  const json = (status: number, body: unknown) =>
    new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json; charset=utf-8" } });
  const refuse = (status: number, error: string, message: string) => json(status, { error, message });
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
  if (req.method !== "POST") return refuse(405, "method", "Méthode non autorisée.");

  let body: Record<string, unknown>;
  try {
    const text = await req.text();
    if (text.length > 2048) return refuse(400, "invalid", "Demande trop longue.");
    body = JSON.parse(text);
    if (!body || typeof body !== "object" || Array.isArray(body)) throw new Error("objet attendu");
  } catch {
    return refuse(400, "invalid", "Demande illisible.");
  }

  try {
    if (body.action === "sync") return json(200, await sync(deps));
    if (body.action !== "apple" && body.action !== "google") return refuse(400, "invalid", "Action inconnue.");
    const kind = body.action;
    const merchantId = typeof body.merchant_id === "string" ? body.merchant_id : "";
    if (!UUID.test(merchantId)) return refuse(400, "invalid", "Restaurant inconnu.");
    if (kind === "apple" ? !deps.apple : !deps.google || !deps.googleApi) {
      return refuse(503, "unconfigured", "Bientôt disponible : l'ajout au Wallet n'est pas encore ouvert.");
    }
    const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
    if (!token) return refuse(401, "unauthenticated", "Connectez-vous à votre compte client.");

    const { serial, link } = await deps.request(token, merchantId, kind);
    if (kind === "apple") {
      if (!link || !LINK.test(link)) throw new Error("lien de téléchargement absent");
      return json(200, { url: `${deps.functionUrl}/pass/${link}` });
    }
    const data = await deps.passData(serial);
    if (!data) return refuse(409, "unavailable", "Cette carte de fidélité n'est pas en service.");
    await deps.googleApi!.upsert("loyaltyClass", loyaltyClass(data, deps.google!));
    await deps.googleApi!.upsert("loyaltyObject", loyaltyObject(data, deps.google!));
    return json(200, { url: await saveUrl(data, deps.google!) });
  } catch (e) {
    if (e instanceof RequestError) return refuse(e.status, e.code, e.message);
    console.error("wallet: erreur", e instanceof Error ? e.message : e);
    return refuse(502, "server", "Le Wallet ne répond pas. Réessayez dans un instant.");
  }
}

/** Cartes modifiées : alerte aux iPhone inscrits, mise à jour chez Google. Les échecs passagers sont remis en file. */
export async function sync(deps: Deps) {
  const out = { apple: { sent: 0, removed: 0, failed: 0 }, google: { updated: 0, failed: 0 }, requeued: 0 };
  for (let round = 0; round < 5; round++) {
    const batch = await deps.claimUpdates(200);
    if (!batch.length) break;
    const retry = new Set<string>();
    const classesDone = new Set<string>();
    // Apple : une alerte par appareil, 20 à la fois
    const jobs = batch.flatMap((u) => u.tokens.map((t) => ({ serial: u.serial, token: t })));
    if (deps.apns) {
      for (let i = 0; i < jobs.length; i += 20) {
        await Promise.all(jobs.slice(i, i + 20).map(async (j) => {
          const r = await deps.apns!(j.token);
          if (r === "sent") out.apple.sent++;
          else if (r === "gone") { out.apple.removed++; await deps.forgetToken(j.token); }
          else { out.apple.failed++; if (r === "retry") retry.add(j.serial); }
        }));
      }
    }
    // Google : l'objet (solde, récompenses) et, une fois par restaurant, la classe (nom, couleur)
    if (deps.google && deps.googleApi) {
      for (const u of batch.filter((x) => x.google)) {
        try {
          const d = await deps.passData(u.serial);
          if (!d) continue;
          if (!classesDone.has(d.merchant.id)) {
            classesDone.add(d.merchant.id);
            await deps.googleApi.update("loyaltyClass", loyaltyClass(d, deps.google));
          }
          await deps.googleApi.update("loyaltyObject", loyaltyObject(d, deps.google));
          out.google.updated++;
        } catch (e) {
          out.google.failed++;
          const status = (e as { status?: number }).status;
          if (status === undefined || status === 429 || status >= 500) retry.add(u.serial);
          console.error("wallet: mise à jour Google impossible", e instanceof Error ? e.message : e);
        }
      }
    }
    if (retry.size) { await deps.requeue([...retry]); out.requeued += retry.size; }
    if (batch.length < 200) break;
  }
  return out;
}

// ----- Téléchargement de la carte Apple -----
async function download(link: string, deps: Deps): Promise<Response> {
  const html = (status: number, title: string, text: string) =>
    new Response(PAGE(title, text), { status, headers: { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" } });
  if (!deps.apple) return html(503, "Bientôt disponible", "L'ajout à Apple Wallet n'est pas encore ouvert.");
  if (!LINK.test(link)) return html(404, "Lien inconnu", "Revenez dans FlashMiam et touchez à nouveau « Ajouter à Apple Wallet ».");
  try {
    const serial = await deps.passByLink(link);
    if (!serial) return html(410, "Lien expiré", "Ce lien n'est valable que 10 minutes. Revenez dans FlashMiam et touchez à nouveau « Ajouter à Apple Wallet ».");
    return await pkpass(serial, deps, null);
  } catch (e) {
    console.error("wallet: carte Apple impossible", e instanceof Error ? e.message : e);
    return html(502, "Carte indisponible", "Réessayez dans un instant.");
  }
}

async function pkpass(serial: string, deps: Deps, authToken: string | null): Promise<Response> {
  const data = await deps.passData(serial);
  if (!data || (authToken !== null && !sameToken(authToken, data.auth_token))) return new Response(null, { status: 401 });
  const file = await buildPkpass(data, deps.apple!);
  return new Response(file, {
    status: 200,
    headers: {
      "Content-Type": "application/vnd.apple.pkpass",
      "Content-Disposition": 'attachment; filename="flashmiam.pkpass"',
      "Cache-Control": "no-store",
      "Last-Modified": new Date(data.changed_at).toUTCString(),
    },
  });
}

// ----- Image de la bande (Google Wallet) -----
async function strip(q: URLSearchParams): Promise<Response> {
  const spec = stripParams(q);
  if (!spec) return new Response("Image inconnue", { status: 400 });
  // Google : 1032 × 336 pixels (proportions de la bande Apple)
  const png = await drawStrip(spec, 1032 / STRIP.width, { width: 1032, height: 336 }).png();
  return new Response(png, { status: 200, headers: { "Content-Type": "image/png", "Cache-Control": "public, max-age=31536000, immutable" } });
}

// ----- Service web d'Apple -----
async function appleService(req: Request, path: string, deps: Deps): Promise<Response> {
  const empty = (status: number) => new Response(null, { status });
  if (!deps.apple) return empty(503);
  const auth = (req.headers.get("Authorization") ?? "").match(/^ApplePass\s+(\S+)$/)?.[1] ?? null;
  try {
    const parts = path.split("/").filter(Boolean).map((p) => { try { return decodeURIComponent(p); } catch { return "\0"; } });
    // /log
    if (parts.length === 1 && parts[0] === "log" && req.method === "POST") {
      const text = (await req.text()).slice(0, 4000);
      try {
        const logs = JSON.parse(text)?.logs;
        if (Array.isArray(logs)) for (const l of logs.slice(0, 20)) console.log("wallet: iPhone :", String(l).slice(0, 300));
      } catch { /* journal illisible : ignoré */ }
      return empty(200);
    }
    // /passes/<type>/<série>
    if (parts.length === 3 && parts[0] === "passes" && req.method === "GET") {
      const [, type, serial] = parts;
      if (type !== deps.apple.passTypeId || !SERIAL.test(serial) || !auth) return empty(401);
      return await pkpass(serial, deps, auth);
    }
    // /devices/<appareil>/registrations/<type>[/<série>]
    if (parts[0] === "devices" && parts[2] === "registrations" && DEVICE.test(parts[1] ?? "") && parts[3] === deps.apple.passTypeId) {
      const device = parts[1];
      if (parts.length === 4 && req.method === "GET") {
        const raw = new URL(req.url).searchParams.get("passesUpdatedSince");
        const since = raw && /^\d{1,16}$/.test(raw) ? Number(raw) : null;
        const r = await deps.serials(device, since);
        if (!r.serials.length) return empty(204);
        return new Response(JSON.stringify({ serialNumbers: r.serials, lastUpdated: r.last }), { status: 200, headers: { "Content-Type": "application/json" } });
      }
      if (parts.length === 5 && (req.method === "POST" || req.method === "DELETE")) {
        const serial = parts[4];
        if (!SERIAL.test(serial) || !auth) return empty(401);
        const data = await deps.passData(serial);
        if (!data || !sameToken(auth, data.auth_token)) return empty(401);
        if (req.method === "DELETE") { await deps.unregister(device, serial); return empty(200); }
        let push = "";
        try { push = String((JSON.parse((await req.text()).slice(0, 1000)) ?? {}).pushToken ?? ""); } catch { /* corps illisible */ }
        if (!PUSH.test(push)) return empty(400);
        return empty((await deps.register(device, push, serial)) === "created" ? 201 : 200);
      }
    }
    return empty(404);
  } catch (e) {
    console.error("wallet: service Apple", e instanceof Error ? e.message : e);
    return empty(500);
  }
}
