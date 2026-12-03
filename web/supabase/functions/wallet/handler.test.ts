// Tests des adresses de la fonction « wallet » (site, téléchargement, service web d'Apple, mises à jour), sans réseau :
// deno test supabase/functions/
import { assert, assertEquals, assertMatch } from "jsr:@std/assert@1";
import type { ApnsResult } from "./apns.ts";
import type { PassData } from "./card.ts";
import type { GoogleConfig } from "./google.ts";
import { type Deps, handle, RequestError, sameToken, stripParams, type Update } from "./handler.ts";
import { appleConfig, rsaKeys, samplePass, unzip } from "./test-helpers.ts";

const FN = "https://exemple.supabase.co/functions/v1/wallet";
const SERIAL = "0123456789abcdef0123456789abcdef";
const LINK = "fedcba9876543210fedcba9876543210";
const MERCHANT = "11111111-2222-4333-8444-555555555555";
const TYPE = "pass.fr.flashmiam.test";
const DEVICE = "a1b2c3d4e5f6";
const PUSH = "ab".repeat(32);

interface Log { calls: string[]; registered: Map<string, string>; requeued: string[]; forgotten: string[]; google: string[] }

async function setup(over: Partial<Deps> = {}, opts: { google?: boolean; apns?: (t: string) => Promise<ApnsResult> } = {}) {
  const { cfg } = await appleConfig();
  const log: Log = { calls: [], registered: new Map(), requeued: [], forgotten: [], google: [] };
  const passes: Record<string, PassData> = { [SERIAL]: samplePass() };
  let google: GoogleConfig | null = null;
  if (opts.google !== false) {
    google = { issuerId: "3388000000012345678", email: "sa@projet.iam.gserviceaccount.com", key: (await rsaKeys()).privateKey, origins: ["https://flashmiam.fr"], siteUrl: "https://flashmiam.fr", functionUrl: FN };
  }
  let queue: Update[] = [];
  const deps: Deps = {
    functionUrl: FN,
    apple: cfg,
    google,
    googleApi: google ? {
      async upsert(kind, r) { log.google.push(`upsert ${kind} ${r.id}`); },
      async update(kind, r) { log.google.push(`update ${kind} ${r.id}`); },
    } : null,
    apns: opts.apns ?? (async () => "sent"),
    async request(token, merchantId, kind) {
      log.calls.push(`request ${token} ${merchantId} ${kind}`);
      if (token === "refus") throw new RequestError(409, "refused", "Cette carte de fidélité n'est pas en service.");
      return { serial: SERIAL, link: kind === "apple" ? LINK : null };
    },
    async passData(serial) { return passes[serial] ?? null; },
    async passByLink(link) { return link === LINK ? SERIAL : null; },
    async register(device, push, serial) {
      const k = `${device}/${serial}`;
      const had = log.registered.has(k);
      log.registered.set(k, push);
      return had ? "exists" : "created";
    },
    async unregister(device, serial) { log.registered.delete(`${device}/${serial}`); },
    async serials(device, since) {
      log.calls.push(`serials ${device} ${since}`);
      return since !== null && since >= 1000 ? { serials: [], last: String(since) } : { serials: [SERIAL], last: "1000" };
    },
    async claimUpdates() { const b = queue; queue = []; return b; },
    async requeue(serials) { log.requeued.push(...serials); },
    async forgetToken(t) { log.forgotten.push(t); },
    ...over,
  };
  return { deps, log, passes, enqueue: (u: Update[]) => { queue = u; } };
}

const post = (body: unknown, headers: Record<string, string> = {}) =>
  new Request(FN, { method: "POST", headers: { "Content-Type": "application/json", Origin: "https://flashmiam.fr", ...headers }, body: typeof body === "string" ? body : JSON.stringify(body) });
const apple = (method: string, path: string, headers: Record<string, string> = {}, body?: string) =>
  new Request(FN + path, { method, headers, body });
const AUTH = { Authorization: "ApplePass " + "a".repeat(40) };

// ----- Site -----
Deno.test("site : CORS, méthode, corps illisible ou trop long, action inconnue", async () => {
  const { deps } = await setup();
  const pre = await handle(new Request(FN, { method: "OPTIONS", headers: { Origin: "https://flashmiam.fr" } }), deps);
  assertEquals(pre.status, 204);
  assertEquals(pre.headers.get("Access-Control-Allow-Origin"), "https://flashmiam.fr");
  assertEquals((await handle(new Request(FN), deps)).status, 405);
  assertEquals((await handle(post("{"), deps)).status, 400);
  assertEquals((await handle(post("x".repeat(3000)), deps)).status, 400);
  assertEquals((await handle(post([1]), deps)).status, 400);
  assertEquals((await handle(post({ action: "autre" }), deps)).status, 400);
  assertEquals((await handle(post({ action: "apple", merchant_id: "pas-un-uuid" }, { Authorization: "Bearer x" }), deps)).status, 400);
  assertEquals((await handle(new Request(FN + "/inconnu"), deps)).status, 404);
});

Deno.test("site : connexion exigée ; Wallet non configuré → bientôt disponible", async () => {
  const { deps, log } = await setup();
  const r = await handle(post({ action: "apple", merchant_id: MERCHANT }), deps);
  assertEquals(r.status, 401);
  assertEquals(log.calls, []);
  const closed = await setup({ apple: null }, { google: false });
  for (const action of ["apple", "google"]) {
    const res = await handle(post({ action, merchant_id: MERCHANT }, { Authorization: "Bearer jeton" }), closed.deps);
    assertEquals(res.status, 503);
    assertMatch((await res.json()).message, /Bientôt disponible/);
  }
  assertEquals(closed.log.calls, []);
});

Deno.test("site : Apple → lien de téléchargement de 10 minutes ; refus de la base transmis", async () => {
  const { deps, log } = await setup();
  const r = await handle(post({ action: "apple", merchant_id: MERCHANT }, { Authorization: "Bearer jeton" }), deps);
  assertEquals(r.status, 200);
  assertEquals(await r.json(), { url: `${FN}/pass/${LINK}` });
  assertEquals(log.calls, [`request jeton ${MERCHANT} apple`]);
  const refused = await handle(post({ action: "apple", merchant_id: MERCHANT }, { Authorization: "Bearer refus" }), deps);
  assertEquals(refused.status, 409);
  assertEquals(await refused.json(), { error: "refused", message: "Cette carte de fidélité n'est pas en service." });
});

Deno.test("site : Google → classe et carte créées chez Google, puis lien signé", async () => {
  const { deps, log } = await setup();
  const r = await handle(post({ action: "google", merchant_id: MERCHANT }, { Authorization: "Bearer jeton" }), deps);
  assertEquals(r.status, 200);
  assertMatch((await r.json()).url, /^https:\/\/pay\.google\.com\/gp\/v\/save\/[\w-]+\.[\w-]+\.[\w-]+$/);
  assertEquals(log.google, [
    "upsert loyaltyClass 3388000000012345678.m11111111222243338444555555555555",
    `upsert loyaltyObject 3388000000012345678.p${SERIAL}`,
  ]);
  // Google indisponible : message d'attente, rien d'autre
  const down = await setup({ googleApi: { upsert: () => Promise.reject(new Error("503")), update: () => Promise.resolve() } });
  const res = await handle(post({ action: "google", merchant_id: MERCHANT }, { Authorization: "Bearer jeton" }), down.deps);
  assertEquals(res.status, 502);
});

// ----- Téléchargement de la carte Apple -----
Deno.test("téléchargement : carte signée, lien inconnu ou expiré", async () => {
  const { deps } = await setup();
  const r = await handle(new Request(`${FN}/pass/${LINK}`), deps);
  assertEquals(r.status, 200);
  assertEquals(r.headers.get("Content-Type"), "application/vnd.apple.pkpass");
  assertEquals(r.headers.get("Cache-Control"), "no-store");
  const files = unzip(new Uint8Array(await r.arrayBuffer()));
  assertEquals(JSON.parse(new TextDecoder().decode(files["pass.json"])).serialNumber, SERIAL);
  const expired = await handle(new Request(`${FN}/pass/${"0".repeat(32)}`), deps);
  assertEquals(expired.status, 410);
  assertMatch(await expired.text(), /10 minutes/);
  assertEquals((await handle(new Request(`${FN}/pass/abc`), deps)).status, 404);
  const closed = await setup({ apple: null });
  assertEquals((await handle(new Request(`${FN}/pass/${LINK}`), closed.deps)).status, 503);
});

// ----- Image de la bande -----
Deno.test("bande Google : image PNG 1032 × 336, paramètres contrôlés, mise en cache", async () => {
  const r = await handle(new Request(`${FN}/strip.png?c=ink&u=visit&g=10&b=3&m=5.10`), (await setup()).deps);
  assertEquals(r.status, 200);
  assertEquals(r.headers.get("Content-Type"), "image/png");
  assertMatch(r.headers.get("Cache-Control")!, /immutable/);
  const png = new Uint8Array(await r.arrayBuffer());
  const v = new DataView(png.buffer);
  assertEquals([v.getUint32(16), v.getUint32(20)], [1032, 336]);
  const q = (s: string) => stripParams(new URLSearchParams(s));
  assert(q("c=gold&u=point&g=300&b=140&m=150.300"));
  assertEquals(q("c=rose&u=visit&g=10&b=3&m=10"), null, "couleur inconnue");
  assertEquals(q("c=ink&u=visit&g=60&b=3&m=60"), null, "trop de tampons");
  assertEquals(q("c=ink&u=visit&g=10&b=11&m=10"), null, "solde au-delà de l'objectif");
  assertEquals(q("c=ink&u=visit&g=10&b=3&m=5.4.10"), null, "paliers dans le désordre");
  assertEquals(q("c=ink&u=visit&g=10&b=3&m=5"), null, "dernier palier ≠ objectif");
  assertEquals(q("c=ink&u=visit&g=10&b=3&m=1.2.3.4.10"), null, "plus de 4 paliers");
  assertEquals(q("c=ink&u=visit&g=10&b=-1&m=10"), null);
  assert(q("c=f0e6d2&u=visit&g=10&b=3&m=10&s=heart&h=square&l=bar")?.bar, "couleur libre, cœurs carrés, barre");
  assertEquals(q("c=808080&u=visit&g=10&b=3&m=10"), null, "couleur libre illisible");
  assertEquals(q("c=F0E6D2&u=visit&g=10&b=3&m=10"), null, "couleur libre : minuscules seulement (adresse unique pour le cache)");
  assertEquals(q("c=constructor&u=visit&g=10&b=3&m=10"), null, "nom hérité d'Object refusé");
  assertEquals(q("c=ink&u=visit&g=10&b=3&m=10&s=skull"), null, "forme inconnue");
  assertEquals(q("c=ink&u=visit&g=10&b=3&m=10&h=oval"), null);
  assertEquals((await handle(new Request(`${FN}/strip.png?c=ink`), (await setup()).deps)).status, 400);
});

// ----- Service web d'Apple -----
Deno.test("Apple : inscription d'un appareil (201 puis 200), jeton de la carte exigé", async () => {
  const { deps, log } = await setup();
  const path = `/v1/devices/${DEVICE}/registrations/${TYPE}/${SERIAL}`;
  const body = JSON.stringify({ pushToken: PUSH });
  assertEquals((await handle(apple("POST", path, AUTH, body), deps)).status, 201);
  assertEquals(log.registered.get(`${DEVICE}/${SERIAL}`), PUSH);
  assertEquals((await handle(apple("POST", path, AUTH, body), deps)).status, 200);
  assertEquals((await handle(apple("POST", path, { Authorization: "ApplePass " + "b".repeat(40) }, body), deps)).status, 401);
  assertEquals((await handle(apple("POST", path, {}, body), deps)).status, 401);
  assertEquals((await handle(apple("POST", path, { Authorization: "Bearer " + "a".repeat(40) }, body), deps)).status, 401);
  assertEquals((await handle(apple("POST", `/v1/devices/${DEVICE}/registrations/${TYPE}/${"f".repeat(32)}`, AUTH, body), deps)).status, 401, "carte inconnue");
  assertEquals((await handle(apple("POST", `/v1/devices/${DEVICE}/registrations/pass.autre/${SERIAL}`, AUTH, body), deps)).status, 404, "autre type de carte");
  assertEquals((await handle(apple("POST", path, AUTH, JSON.stringify({ pushToken: "zz" })), deps)).status, 400);
  assertEquals((await handle(apple("POST", path, AUTH, "{"), deps)).status, 400);
  assertEquals((await handle(apple("POST", `/v1/devices/a%2Fb/registrations/${TYPE}/${SERIAL}`, AUTH, body), deps)).status, 404, "appareil invalide");
  assertEquals((await handle(apple("POST", `/v1/devices/%E0%A4%A/registrations/${TYPE}/${SERIAL}`, AUTH, body), deps)).status, 404, "adresse mal encodée");
  // Désinscription
  assertEquals((await handle(apple("DELETE", path, AUTH), deps)).status, 200);
  assertEquals(log.registered.size, 0);
  assertEquals((await handle(apple("DELETE", path, {}), deps)).status, 401);
});

Deno.test("Apple : cartes modifiées depuis un repère (200 avec liste, 204 sinon)", async () => {
  const { deps, log } = await setup();
  const list = await handle(apple("GET", `/v1/devices/${DEVICE}/registrations/${TYPE}`), deps);
  assertEquals(list.status, 200);
  assertEquals(await list.json(), { serialNumbers: [SERIAL], lastUpdated: "1000" });
  const none = await handle(apple("GET", `/v1/devices/${DEVICE}/registrations/${TYPE}?passesUpdatedSince=1000`), deps);
  assertEquals(none.status, 204);
  await handle(apple("GET", `/v1/devices/${DEVICE}/registrations/${TYPE}?passesUpdatedSince=abc`), deps);
  assertEquals(log.calls, [`serials ${DEVICE} null`, `serials ${DEVICE} 1000`, `serials ${DEVICE} null`]);
});

Deno.test("Apple : dernière version de la carte (jeton exigé), journal de l'iPhone", async () => {
  const { deps } = await setup();
  const ok = await handle(apple("GET", `/v1/passes/${TYPE}/${SERIAL}`, AUTH), deps);
  assertEquals(ok.status, 200);
  assertEquals(ok.headers.get("Content-Type"), "application/vnd.apple.pkpass");
  assert(ok.headers.get("Last-Modified"));
  assert(unzip(new Uint8Array(await ok.arrayBuffer()))["signature"]);
  assertEquals((await handle(apple("GET", `/v1/passes/${TYPE}/${SERIAL}`), deps)).status, 401);
  assertEquals((await handle(apple("GET", `/v1/passes/${TYPE}/${SERIAL}`, { Authorization: "ApplePass " + "a".repeat(39) }), deps)).status, 401);
  assertEquals((await handle(apple("GET", `/v1/passes/pass.autre/${SERIAL}`, AUTH), deps)).status, 401);
  assertEquals((await handle(apple("POST", "/v1/log", {}, JSON.stringify({ logs: ["erreur de test"] })), deps)).status, 200);
  assertEquals((await handle(apple("POST", "/v1/log", {}, "pas du JSON"), deps)).status, 200);
  assertEquals((await handle(apple("GET", "/v1/inconnu"), deps)).status, 404);
  const closed = await setup({ apple: null });
  assertEquals((await handle(apple("GET", `/v1/passes/${TYPE}/${SERIAL}`, AUTH), closed.deps)).status, 503);
});

Deno.test("adresses : préfixe /functions/v1/wallet ou /wallet, barre finale tolérée", async () => {
  const { deps } = await setup();
  for (const base of ["https://x.supabase.co/functions/v1/wallet", "http://localhost:54321/wallet"]) {
    assertEquals((await handle(new Request(`${base}/v1/devices/${DEVICE}/registrations/${TYPE}/`), deps)).status, 200);
  }
});

// ----- Mises à jour -----
Deno.test("sync : alerte à chaque iPhone, appareil oublié si refusé, échec passager remis en file", async () => {
  const results: Record<string, ApnsResult> = { ["aa".repeat(32)]: "sent", ["bb".repeat(32)]: "gone", ["cc".repeat(32)]: "retry", ["dd".repeat(32)]: "failed" };
  const sentTo: string[] = [];
  const { deps, log, enqueue } = await setup({}, { google: false, apns: async (t) => { sentTo.push(t); return results[t]; } });
  enqueue([
    { serial: "1".repeat(32), google: false, tokens: ["aa".repeat(32), "bb".repeat(32)] },
    { serial: "2".repeat(32), google: false, tokens: ["cc".repeat(32)] },
    { serial: "3".repeat(32), google: false, tokens: ["dd".repeat(32)] },
    { serial: "4".repeat(32), google: false, tokens: [] },
  ]);
  const r = await handle(post({ action: "sync" }), deps);
  assertEquals(r.status, 200);
  assertEquals(await r.json(), { apple: { sent: 1, removed: 1, failed: 2 }, google: { updated: 0, failed: 0 }, requeued: 1 });
  assertEquals(sentTo.length, 4);
  assertEquals(log.forgotten, ["bb".repeat(32)]);
  assertEquals(log.requeued, ["2".repeat(32)], "refus définitif (4xx) : pas remis en file");
  // File vide : rien à faire
  assertEquals(await (await handle(post({ action: "sync" }), deps)).json(), { apple: { sent: 0, removed: 0, failed: 0 }, google: { updated: 0, failed: 0 }, requeued: 0 });
});

Deno.test("sync : Google mis à jour (classe une fois par restaurant), erreurs passagères remises en file", async () => {
  const { deps, log, passes, enqueue } = await setup();
  const s2 = "2".repeat(32), s3 = "3".repeat(32), s4 = "4".repeat(32);
  passes[s2] = samplePass({ serial: s2 });
  passes[s3] = samplePass({ serial: s3 });
  passes[s4] = samplePass({ serial: s4 });
  let n = 0;
  deps.googleApi = {
    async upsert() {},
    async update(kind, r) {
      log.google.push(`${kind} ${r.id.split(".")[1]}`);
      if (kind === "loyaltyObject" && r.id.endsWith(s3)) throw Object.assign(new Error("Google 503"), { status: 503 });
      if (kind === "loyaltyObject" && r.id.endsWith(s4)) throw Object.assign(new Error("Google 400"), { status: 400 });
      n++;
    },
  };
  enqueue([
    { serial: SERIAL, google: true, tokens: [] },
    { serial: s2, google: true, tokens: [] },
    { serial: s3, google: true, tokens: [] },
    { serial: s4, google: true, tokens: [] },
    { serial: "9".repeat(32), google: true, tokens: [] },   // carte disparue entre-temps
    { serial: "8".repeat(32), google: false, tokens: [] },
  ]);
  const out = await (await handle(post({ action: "sync" }), deps)).json();
  assertEquals(out.google, { updated: 2, failed: 2 });
  assertEquals(log.google.filter((c) => c.startsWith("loyaltyClass")).length, 1, "une mise à jour de classe par restaurant");
  assertEquals(log.requeued, [s3]);
  assertEquals(n, 3);
});

Deno.test("sync : plusieurs lots de 200 traités à la suite (5 au plus)", async () => {
  let claims = 0;
  const { deps } = await setup({
    async claimUpdates() {
      claims++;
      return Array.from({ length: 200 }, (_, i) => ({ serial: String(i).padStart(32, "0"), google: false, tokens: [] }));
    },
  }, { google: false });
  await handle(post({ action: "sync" }), deps);
  assertEquals(claims, 5);
});

Deno.test("jeton de la carte : comparaison exacte", () => {
  assert(sameToken("abc", "abc"));
  assert(!sameToken("abc", "abd"));
  assert(!sameToken("abc", "ab"));
});
