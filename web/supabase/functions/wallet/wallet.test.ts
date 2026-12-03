// Tests des briques de la carte Wallet (ZIP, PNG, signature, carte Apple, carte Google, alertes), sans réseau :
// deno test supabase/functions/
import { assert, assertEquals, assertMatch, assertRejects } from "jsr:@std/assert@1";
import { appleConfig, fakeCert, rsaKeys, samplePass, unzip } from "./test-helpers.ts";
import { apnsTokenAuth, sendPassUpdate } from "./apns.ts";
import { appLink, earnText, expiryRule, formatCode, howText, statusOf } from "./card.ts";
import { children, importRsaKey, issuerAndSerial, oid, pemBlocks, read, signDetached, tlv } from "./cms.ts";
import { classId, GoogleApi, type GoogleConfig, loyaltyClass, loyaltyObject, objectId, saveUrl, stripUrl } from "./google.ts";
import { buildPkpass, passJson } from "./pass.ts";
import { drawStrip, encodePng, hexToRgb } from "./png.ts";
import { type Bytes, crc32, zip } from "./zip.ts";

async function inflate(data: Bytes): Promise<Bytes> {
  return new Uint8Array(await new Response(new Blob([data]).stream().pipeThrough(new DecompressionStream("deflate"))).arrayBuffer());
}
/** Pixels d'un PNG produit par encodePng (RGBA 8 bits, filtre 0). */
async function decodePng(png: Bytes) {
  const v = new DataView(png.buffer, png.byteOffset);
  const width = v.getUint32(16), height = v.getUint32(20);
  let at = 8;
  const idat: Bytes[] = [];
  while (at < png.length) {
    const len = v.getUint32(at), type = new TextDecoder().decode(png.subarray(at + 4, at + 8));
    assertEquals(crc32(png.subarray(at + 4, at + 8 + len)), v.getUint32(at + 8 + len), `CRC du bloc ${type}`);
    if (type === "IDAT") idat.push(png.subarray(at + 8, at + 8 + len));
    at += 12 + len;
  }
  const raw = await inflate(idat[0]);
  const px = (x: number, y: number) => [...raw.subarray(y * (width * 4 + 1) + 1 + x * 4, y * (width * 4 + 1) + 1 + x * 4 + 4)];
  return { width, height, raw, px };
}

// ----- ZIP -----
Deno.test("CRC-32 : valeur de référence", () => {
  assertEquals(crc32(new TextEncoder().encode("123456789")), 0xcbf43926);
});

Deno.test("ZIP : fichiers relus à l'identique (noms UTF-8)", () => {
  const files = { "pass.json": new TextEncoder().encode('{"a":1}'), "logo@2x.png": Uint8Array.of(1, 2, 3), "é.txt": new Uint8Array(0) };
  const z = zip(Object.entries(files).map(([name, data]) => ({ name, data })));
  const back = unzip(z);
  assertEquals(Object.keys(back), Object.keys(files));
  for (const [k, v] of Object.entries(files)) assertEquals([...back[k]], [...v]);
});

// ----- PNG -----
Deno.test("PNG : en-tête, blocs et pixels relus", async () => {
  const rgba = new Uint8Array(3 * 2 * 4).map((_, i) => (i * 37) & 0xff);
  const png = await encodePng(3, 2, rgba);
  assertEquals([...png.subarray(0, 8)], [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
  const d = await decodePng(png);
  assertEquals([d.width, d.height], [3, 2]);
  assertEquals(d.px(2, 1), [...rgba.subarray(20, 24)]);
  await assertRejects(() => encodePng(3, 3, rgba));
});

Deno.test("bande : tampons gagnés pleins, cases vides en creux, taille Apple @2x", async () => {
  const ink = hexToRgb("#1d2235"), white = hexToRgb("#ffffff");
  const c = drawStrip({ bg: ink, fg: white, unit: "visit", balance: 3, goal: 10, marks: [5, 10] }, 2);
  assertEquals([c.width, c.height], [750, 246]);
  const d = await decodePng(await c.png());
  // 10 cases de 27 points (54 px) espacées de 8 points, centrées : la 1re case pleine, la 4e vide en son centre
  const d0 = Math.min(60, (750 - 64 - 9 * 16) / 10), x0 = (750 - (10 * d0 + 9 * 16)) / 2, cy = 123;
  const center = (i: number) => Math.round(x0 + i * (d0 + 16) + d0 / 2);
  assertEquals(d.px(center(0) - Math.round(d0 * 0.35), cy), [255, 255, 255, 255], "case gagnée : pleine");
  assertEquals(d.px(center(3) - Math.round(d0 * 0.3), cy), [0x1d, 0x22, 0x35, 255], "case à gagner : vide au centre");
  assertEquals(d.px(5, 5), [0x1d, 0x22, 0x35, 255], "fond de la couleur de la carte");
});

Deno.test("bande : tampons du restaurateur (cœurs carrés), barre pour une carte à tampons", async () => {
  const bg = hexToRgb("#123456"), fg = hexToRgb("#ffffff");
  const c = drawStrip({ bg, fg, unit: "visit", balance: 3, goal: 10, marks: [10], stamp: "heart", shape: "square" }, 2);
  const d = await decodePng(await c.png());
  const d0 = Math.min(60, (750 - 64 - 9 * 16) / 10), x0 = (750 - (10 * d0 + 9 * 16)) / 2, cy = 123;
  const left = Math.round(x0 + d0 * 0.12), top = Math.round(cy - d0 / 2 + d0 * 0.12);   // près du coin de la 1re case
  assertEquals(d.px(left, top), [255, 255, 255, 255], "case gagnée carrée : coin plein");
  assertEquals(d.px(Math.round(x0 + d0 / 2), cy), [0x12, 0x34, 0x56, 255], "cœur découpé au centre");
  const round = await decodePng(await drawStrip({ bg, fg, unit: "visit", balance: 3, goal: 10, marks: [10] }, 2).png());
  assertEquals(round.px(left, top), [0x12, 0x34, 0x56, 255], "case ronde : coin vide");
  const bar = await decodePng(await drawStrip({ bg, fg, unit: "visit", balance: 3, goal: 10, marks: [10], bar: true }, 1).png());
  assertEquals(bar.px(16 + 20, 123 - 34 + 5), [255, 255, 255, 255], "présentation en barre");
});

Deno.test("bande : barre de progression pour une carte à points", async () => {
  const c = drawStrip({ bg: hexToRgb("#0b5e8a"), fg: hexToRgb("#ffffff"), unit: "point", balance: 150, goal: 300, marks: [300] }, 1);
  const d = await decodePng(await c.png());
  const y = 123 - 34 + 5;
  assertEquals(d.px(16 + 60, y), [255, 255, 255, 255], "début de la barre : rempli");
  assert(d.px(16 + 250, y)[0] < 255 && d.px(16 + 250, y)[0] > 0x0b, "fin de la barre : piste estompée");
});

// ----- Signature -----
Deno.test("signature PKCS #7 : attributs signés, empreinte du manifeste, signature RSA vérifiable", async () => {
  const keys = await rsaKeys();
  const content = new TextEncoder().encode('{"pass.json":"abc"}');
  const cert = fakeCert(), wwdr = fakeCert(0x0456);
  const sig = await signDetached(content, cert, [wwdr], keys.privateKey, new Date(Date.UTC(2026, 11, 2, 9, 30, 5)));
  const root = read(sig, 0);
  assertEquals(root.end, sig.length);
  const [type, wrapped] = children(sig, root);
  assertEquals([...sig.subarray(type.start, type.end)], [...oid("1.2.840.113549.1.7.2")]);
  const signedData = children(sig, wrapped)[0];
  const [version, , encap, certs, infos] = children(sig, signedData);
  assertEquals([...sig.subarray(version.start, version.end)], [2, 1, 1]);
  assertEquals(children(sig, encap).length, 1, "contenu détaché");
  assertEquals(children(sig, certs).map((n) => [...sig.subarray(n.start, n.end)]), [[...cert], [...wwdr]]);
  const info = children(sig, infos)[0];
  const [, sid, , attrs, , signature] = children(sig, info);
  const { issuer, serial } = issuerAndSerial(cert);
  assertEquals([...sig.subarray(sid.start, sid.end)], [...tlv(0x30, issuer, serial)]);
  // Ce qui est signé : les attributs, avec l'étiquette SET (0x31) à la place de [0]
  const signed = sig.slice(attrs.start, attrs.end);
  signed[0] = 0x31;
  const sigBytes = sig.subarray(signature.start + signature.header, signature.end);
  assert(await crypto.subtle.verify("RSASSA-PKCS1-v1_5", keys.publicKey, sigBytes, signed), "signature RSA valable");
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", content));
  const attrList = children(sig, attrs).map((a) => sig.subarray(a.start, a.end));
  assert(attrList.some((a) => a.join(",").includes(digest.join(","))), "empreinte SHA-256 du manifeste");
  assert(attrList.some((a) => new TextDecoder().decode(a).includes("261202093005Z")), "date de signature");
});

Deno.test("clés PEM : PKCS #8, PKCS #1 et retours à la ligne échappés", async () => {
  const keys = await rsaKeys();
  const pkcs8 = new Uint8Array(await crypto.subtle.exportKey("pkcs8", keys.privateKey));
  const b64 = btoa(String.fromCharCode(...pkcs8)).replace(/.{64}/g, "$&\n");
  const label = "PRIVATE " + "KEY";
  const k1 = await importRsaKey(`-----BEGIN ${label}-----\n${b64}\n-----END ${label}-----`);
  const k2 = await importRsaKey(`-----BEGIN ${label}-----\\n${b64.replace(/\n/g, "\\n")}\\n-----END ${label}-----`);
  // PKCS #1 : la clé RSA nue, contenue dans le PKCS #8 (dernier OCTET STRING)
  const outer = children(pkcs8, read(pkcs8, 0));
  const pkcs1 = pkcs8.slice(outer[2].start + outer[2].header, outer[2].end);
  const label1 = "RSA " + label;
  const b641 = btoa(String.fromCharCode(...pkcs1));
  const k3 = await importRsaKey(`-----BEGIN ${label1}-----\n${b641}\n-----END ${label1}-----`);
  const msg = new TextEncoder().encode("test");
  for (const k of [k1, k2, k3]) assert(await crypto.subtle.verify("RSASSA-PKCS1-v1_5", keys.publicKey, await crypto.subtle.sign("RSASSA-PKCS1-v1_5", k, msg), msg));
  await assertRejects(() => importRsaKey("pas une clé"));
  assertEquals(pemBlocks("-----BEGIN CERTIFICATE-----\nAAEC\n-----END CERTIFICATE-----\n-----BEGIN CERTIFICATE-----\nAwQ=\n-----END CERTIFICATE-----", "CERTIFICATE").map((b) => [...b]), [[0, 1, 2], [3, 4]]);
});

// ----- Carte : textes -----
Deno.test("textes : code lisible, gain, lien, état de la carte", () => {
  assertEquals(formatCode("ABCDE0123456789FGHJK"), "ABCDE 01234 56789 FGHJK");
  assertEquals(earnText(samplePass().card), "1 tampon par passage");
  assertEquals(earnText(samplePass({}, { unit: "point", per_visit: 10, per_euro: 1 }).card), "10 points par passage et 1 point par euro dépensé");
  assertEquals(earnText(samplePass({}, { unit: "point", per_visit: 0, per_euro: 2 }).card), "2 points par euro dépensé");
  assertEquals(appLink("https://flashmiam.fr/", "abc"), "https://flashmiam.fr/?r=abc&t=loyalty");
  assertEquals(statusOf(samplePass()), null);
  assertEquals(statusOf(samplePass({}, { paused: true }))?.label, "Carte en pause");
  assertEquals(statusOf(samplePass({}, { active: false }))?.label, "Carte arrêtée");
  assertEquals(statusOf(samplePass({ merchant: { ...samplePass().merchant, published: false } }))?.label, "Carte indisponible");
  assertEquals(expiryRule(samplePass({}, { expiry: { type: "idle", days: 60, warn: 7 } }).card), "Vos tampons sont remis à zéro après 2 mois sans passage.");
  assertEquals(expiryRule(samplePass({}, { unit: "point", expiry: { type: "fixed", days: 365, warn: 14 } }).card),
    "Vos points sont remis à zéro 1 an après le premier de la carte en cours.");
  assertEquals(expiryRule(samplePass().card), null);
  assertMatch(howText(samplePass({}, { birthday: { label: "Un dessert offert", days: 14 } })), /anniversaire.*Un dessert offert\.$/);
});

// ----- Carte Apple -----
Deno.test("pass.json : carte de magasin, QR code, couleurs, champs dans les limites d'Apple", async () => {
  const { cfg } = await appleConfig();
  const p = passJson(samplePass(), cfg) as Record<string, any>;
  assertEquals(p.formatVersion, 1);
  assertEquals(p.passTypeIdentifier, "pass.fr.flashmiam.test");
  assertEquals(p.teamIdentifier, "ABCDE12345");
  assertEquals(p.serialNumber, "0123456789abcdef0123456789abcdef");
  assertEquals(p.authenticationToken, "a".repeat(40));
  assertEquals(p.webServiceURL, "https://exemple.supabase.co/functions/v1/wallet");
  assertEquals(p.sharingProhibited, true);
  assertEquals(p.barcodes, [{ format: "PKBarcodeFormatQR", message: "ABCDE0123456789FGHJK", messageEncoding: "iso-8859-1", altText: "ABCDE 01234 56789 FGHJK" }]);
  assertEquals([p.backgroundColor, p.foregroundColor], ["rgb(29, 34, 53)", "rgb(255, 255, 255)"]);
  assertMatch(p.labelColor, /^rgb\(\d+, \d+, \d+\)$/);
  assertEquals(p.logoText, "Le Bon Burger");
  const s = p.storeCard;
  assertEquals(s.headerFields[0].value, "3 / 10");
  assertEquals(s.headerFields[0].changeMessage, "Tampons : %@");
  assert(s.changeMessage === undefined);
  assertEquals(s.primaryFields, [], "tampons dessinés sur la bande : pas de texte par-dessus");
  assert(s.secondaryFields.length + s.auxiliaryFields.length <= 4);
  assertEquals(s.secondaryFields.map((f: any) => f.key), ["next", "remaining"]);
  assertEquals(s.secondaryFields[1].value, "2 tampons");
  assertEquals(p.locations[0].latitude, 47.21);
  const keys = [...s.headerFields, ...s.primaryFields, ...s.secondaryFields, ...s.auxiliaryFields, ...s.backFields].map((f: any) => f.key);
  assertEquals(new Set(keys).size, keys.length, "clés de champ uniques");
  for (const f of s.backFields) assert(typeof f.value === "string" && f.value.length > 0, f.key);
});

Deno.test("pass.json : récompense à demander, carte en pause, carte à points", async () => {
  const { cfg } = await appleConfig();
  const won = passJson(samplePass({ available: [{ label: "Un café offert", expires_at: "2027-03-01T10:00:00Z" }] }), cfg) as Record<string, any>;
  assertEquals(won.storeCard.secondaryFields[0].key, "reward");
  assertEquals(won.storeCard.secondaryFields[0].changeMessage, "Récompense gagnée : %@");
  assertMatch(won.storeCard.backFields.find((f: any) => f.key === "available").value, /jusqu'au 1 mars 2027/);
  const paused = passJson(samplePass({ available: [{ label: "Un café offert", expires_at: null }] }, { paused: true }), cfg) as Record<string, any>;
  const keys = [...paused.storeCard.secondaryFields, ...paused.storeCard.auxiliaryFields].map((f: any) => f.key);
  assertEquals(keys, ["status", "reward", "next", "remaining"]);
  assertEquals(paused.locations, undefined, "carte en pause : pas proposée près du restaurant");
  const stopped = passJson(samplePass({}, { active: false }), cfg) as Record<string, any>;
  assertEquals([...stopped.storeCard.secondaryFields, ...stopped.storeCard.auxiliaryFields].map((f: any) => f.key), ["status"]);
  const points = passJson(samplePass({ balance: 140, next: { at: 300, label: "Un menu", level: 1, remaining: 160 } },
    { unit: "point", per_visit: 10, per_euro: 1, rewards: [{ at: 300, label: "Un menu" }], goal: 300, color: "gold" }), cfg) as Record<string, any>;
  assertEquals(points.storeCard.primaryFields, [{ key: "progress", label: "points sur 300", value: 140 }]);
  assertEquals(points.storeCard.headerFields[0].changeMessage, "Points : %@");
  assertEquals(points.foregroundColor, "rgb(22, 33, 58)");
});

Deno.test("pass.json : couleur libre (texte lisible), date de remise à zéro, cadeau d'anniversaire", async () => {
  const { cfg } = await appleConfig();
  const light = passJson(samplePass({}, { color: "custom", bg: "#f0e6d2" }), cfg) as Record<string, any>;
  assertEquals([light.backgroundColor, light.foregroundColor], ["rgb(240, 230, 210)", "rgb(22, 33, 58)"]);
  const dark = passJson(samplePass({}, { color: "custom", bg: "#123456" }), cfg) as Record<string, any>;
  assertEquals(dark.foregroundColor, "rgb(255, 255, 255)");
  const exp = passJson(samplePass({ expires_at: "2027-02-01T10:00:00Z" }, { expiry: { type: "idle", days: 60, warn: 7 } }), cfg) as Record<string, any>;
  const f = [...exp.storeCard.secondaryFields, ...exp.storeCard.auxiliaryFields].find((x: any) => x.key === "expires");
  assertEquals([f.label, f.value], ["TAMPONS JUSQU'AU", "1 février 2027"]);
  assertMatch(exp.storeCard.backFields.find((x: any) => x.key === "how").value, /remis à zéro après 2 mois sans passage/);
  const empty = passJson(samplePass({ balance: 0, expires_at: null }, { expiry: { type: "idle", days: 60, warn: 7 } }), cfg) as Record<string, any>;
  assert(![...empty.storeCard.secondaryFields, ...empty.storeCard.auxiliaryFields].some((x: any) => x.key === "expires"), "rien à perdre : pas de date");
  const gift = passJson(samplePass({ available: [{ label: "Un dessert", expires_at: "2027-01-10T10:00:00Z", birthday: true }] }), cfg) as Record<string, any>;
  assertMatch(gift.storeCard.backFields.find((x: any) => x.key === "available").value, /^Cadeau d'anniversaire : Un dessert \(jusqu'au 10 janvier 2027\)$/);
});

Deno.test("carte .pkpass : fichiers attendus, manifeste SHA-1 exact, signature du manifeste", async () => {
  const { cfg, keys } = await appleConfig();
  const files = unzip(await buildPkpass(samplePass(), cfg));
  for (const name of ["pass.json", "manifest.json", "signature", "icon.png", "icon@2x.png", "icon@3x.png", "logo.png", "logo@2x.png", "logo@3x.png", "strip.png", "strip@2x.png", "strip@3x.png"]) {
    assert(files[name]?.length > 0, name);
  }
  const manifest = JSON.parse(new TextDecoder().decode(files["manifest.json"]));
  assertEquals(Object.keys(manifest).sort(), Object.keys(files).filter((n) => n !== "manifest.json" && n !== "signature").sort());
  for (const [name, sha1] of Object.entries(manifest)) {
    const h = [...new Uint8Array(await crypto.subtle.digest("SHA-1", files[name]))].map((x) => x.toString(16).padStart(2, "0")).join("");
    assertEquals(h, sha1, name);
  }
  const strip3 = await decodePng(files["strip@3x.png"]);
  assertEquals([strip3.width, strip3.height], [1125, 369]);
  const logo = files["logo@2x.png"];
  assertEquals(new DataView(logo.buffer, logo.byteOffset).getUint32(20), 100, "logo : 50 points de haut");
  // La signature porte sur le manifeste
  const sig = files.signature;
  const signedData = children(sig, children(sig, children(sig, read(sig, 0))[1])[0]);
  const info = children(sig, signedData[4])[0];
  const [, , , attrs, , signature] = children(sig, info);
  const signed = sig.slice(attrs.start, attrs.end);
  signed[0] = 0x31;
  assert(await crypto.subtle.verify("RSASSA-PKCS1-v1_5", keys.publicKey, sig.subarray(signature.start + signature.header, signature.end), signed));
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", files["manifest.json"]));
  assert(signed.join(",").includes(digest.join(",")));
});

// ----- Google Wallet -----
async function googleConfig(): Promise<{ cfg: GoogleConfig; keys: CryptoKeyPair }> {
  const keys = await rsaKeys();
  return { keys, cfg: { issuerId: "3388000000012345678", email: "wallet@projet.iam.gserviceaccount.com", key: keys.privateKey, origins: ["https://flashmiam.fr"], siteUrl: "https://flashmiam.fr", functionUrl: "https://exemple.supabase.co/functions/v1/wallet" } };
}
function decodeJwt(jwt: string) {
  const [h, p] = jwt.split(".").map((s) => s.replace(/-/g, "+").replace(/_/g, "/"));
  return { header: JSON.parse(atob(h)), payload: JSON.parse(new TextDecoder().decode(Uint8Array.from(atob(p), (c) => c.charCodeAt(0)))) };
}
async function verifyJwt(jwt: string, key: CryptoKey) {
  const [h, p, s] = jwt.split(".");
  const sig = Uint8Array.from(atob(s.replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0));
  return await crypto.subtle.verify("RSASSA-PKCS1-v1_5", key, sig, new TextEncoder().encode(h + "." + p));
}

Deno.test("Google : classe du restaurant et carte du client", async () => {
  const { cfg } = await googleConfig();
  const d = samplePass({ available: [{ label: "Un café offert", expires_at: null }] });
  const cls = loyaltyClass(d, cfg);
  assertEquals(cls.id, "3388000000012345678.m11111111222243338444555555555555");
  assertEquals(cls.issuerName, "Le Bon Burger");
  assertEquals(cls.hexBackgroundColor, "#1d2235");
  assertEquals(cls.programLogo.sourceUri.uri, "https://flashmiam.fr/icon-1024.png");
  const obj = loyaltyObject(d, cfg) as Record<string, any>;
  assertEquals(obj.id, "3388000000012345678.p0123456789abcdef0123456789abcdef");
  assertMatch(obj.id, /^\d+\.[A-Za-z0-9._-]+$/);
  assertEquals(obj.classId, cls.id);
  assertEquals(obj.state, "ACTIVE");
  assertEquals(obj.loyaltyPoints, { label: "Tampons", balance: { string: "3 / 10" } });
  assertEquals(obj.barcode, { type: "QR_CODE", value: "ABCDE0123456789FGHJK", alternateText: "ABCDE 01234 56789 FGHJK" });
  assertEquals(obj.textModulesData[0].id, "available");
  assertEquals(new Set(obj.textModulesData.map((m: any) => m.id)).size, obj.textModulesData.length);
  assertEquals(obj.heroImage.sourceUri.uri, "https://exemple.supabase.co/functions/v1/wallet/strip.png?c=ink&u=visit&g=10&b=3&m=5.10");
  assertEquals(obj.linksModuleData.uris[0].uri, "https://flashmiam.fr/?r=11111111-2222-4333-8444-555555555555&t=loyalty");
  assertEquals(stripUrl(cfg.functionUrl, d), obj.heroImage.sourceUri.uri);
  const custom = samplePass({ expires_at: "2027-02-01T10:00:00Z" }, { color: "custom", bg: "#F0E6D2", stamp: "star", shape: "square", layout: "bar", expiry: { type: "idle", days: 60, warn: 7 } });
  assertEquals(loyaltyClass(custom, cfg).hexBackgroundColor, "#f0e6d2");
  assertEquals(stripUrl(cfg.functionUrl, custom), "https://exemple.supabase.co/functions/v1/wallet/strip.png?c=f0e6d2&u=visit&g=10&b=3&m=5.10&s=star&h=square&l=bar");
  assertMatch((loyaltyObject(custom, cfg) as any).textModulesData.find((m: any) => m.id === "expires").body, /remis à zéro le 1 février 2027/);
});

Deno.test("Google : lien « Ajouter à Google Wallet » signé, qui ne contient que la référence de la carte", async () => {
  const { cfg, keys } = await googleConfig();
  const url = await saveUrl(samplePass(), cfg, Date.UTC(2026, 11, 2));
  assertMatch(url, /^https:\/\/pay\.google\.com\/gp\/v\/save\/[\w-]+\.[\w-]+\.[\w-]+$/);
  const jwt = url.split("/").pop()!;
  assert(await verifyJwt(jwt, keys.publicKey));
  const { header, payload } = decodeJwt(jwt);
  assertEquals(header, { alg: "RS256", typ: "JWT" });
  assertEquals(payload.iss, cfg.email);
  assertEquals(payload.aud, "google");
  assertEquals(payload.typ, "savetowallet");
  assertEquals(payload.origins, ["https://flashmiam.fr"]);
  assertEquals(payload.payload, { loyaltyObjects: [{ id: objectId(cfg, "0123456789abcdef0123456789abcdef"), classId: classId(cfg, "11111111-2222-4333-8444-555555555555") }] });
});

Deno.test("Google : jeton d'accès mis en cache, création puis mise à jour (409), mise à jour puis création (404)", async () => {
  const { cfg, keys } = await googleConfig();
  const calls: string[] = [];
  let tokens = 0;
  const exists = new Set<string>(["loyaltyClass"]);
  let now = Date.UTC(2026, 11, 2);
  const api = new GoogleApi(cfg, async (url, init) => {
    if (url === "https://oauth2.googleapis.com/token") {
      tokens++;
      const form = new URLSearchParams(String(init.body));
      assertEquals(form.get("grant_type"), "urn:ietf:params:oauth:grant-type:jwt-bearer");
      assert(await verifyJwt(form.get("assertion")!, keys.publicKey));
      assertEquals(decodeJwt(form.get("assertion")!).payload.scope, "https://www.googleapis.com/auth/wallet_object.issuer");
      return Response.json({ access_token: "jeton-" + tokens });
    }
    assertEquals(new Headers(init.headers).get("Authorization"), "Bearer jeton-" + tokens);
    const path = url.replace("https://walletobjects.googleapis.com/walletobjects/v1/", "");
    calls.push(`${init.method} ${path.split("/")[0]}${path.includes("/") ? "/…" : ""}`);
    const kind = path.split("/")[0];
    if (init.method === "POST") { if (exists.has(kind)) return new Response("{}", { status: 409 }); exists.add(kind); return Response.json({}); }
    return exists.has(kind) ? Response.json({}) : new Response("{}", { status: 404 });
  }, () => now);
  await api.upsert("loyaltyClass", { id: "c" });
  assertEquals(calls, ["POST loyaltyClass", "PATCH loyaltyClass/…"]);
  calls.length = 0;
  await api.update("loyaltyObject", { id: "o" });
  assertEquals(calls, ["PATCH loyaltyObject/…", "POST loyaltyObject"]);
  assertEquals(tokens, 1, "un seul jeton d'accès");
  now += 51 * 60 * 1000;
  await api.update("loyaltyObject", { id: "o" });
  assertEquals(tokens, 2, "jeton renouvelé après 50 minutes");
});

Deno.test("Google : refus de l'API remonté avec son code", async () => {
  const { cfg } = await googleConfig();
  const api = new GoogleApi(cfg, async (url) => url.includes("oauth2") ? Response.json({ access_token: "t" }) : new Response("{}", { status: 403 }));
  const e = await assertRejects(() => api.upsert("loyaltyObject", { id: "o" }));
  assertEquals((e as { status: number }).status, 403);
  const denied = new GoogleApi(cfg, async () => new Response("{}", { status: 400 }));
  await assertRejects(() => denied.update("loyaltyObject", { id: "o" }));
});

// ----- Alertes Apple -----
Deno.test("APNs : message vide vers l'appareil, sujet = type de carte ; jeton refusé → appareil oublié", async () => {
  const seen: { url: string; init: RequestInit }[] = [];
  const reply = (status: number, text = "") => async (url: string, init: RequestInit) => { seen.push({ url, init }); return { status, text: async () => text }; };
  const token = "ab".repeat(32);
  assertEquals(await sendPassUpdate(reply(200), "pass.fr.flashmiam.test", token), "sent");
  assertEquals(seen[0].url, `https://api.push.apple.com/3/device/${token}`);
  assertEquals(seen[0].init.body, "{}");
  assertEquals((seen[0].init.headers as Record<string, string>)["apns-topic"], "pass.fr.flashmiam.test");
  assertEquals(await sendPassUpdate(reply(410), "t", token), "gone");
  assertEquals(await sendPassUpdate(reply(400, '{"reason":"BadDeviceToken"}'), "t", token), "gone");
  assertEquals(await sendPassUpdate(reply(400, '{"reason":"DeviceTokenNotForTopic"}'), "t", token), "failed");
  assertEquals(await sendPassUpdate(reply(503), "t", token), "retry");
  assertEquals(await sendPassUpdate(reply(429), "t", token), "retry");
  assertEquals(await sendPassUpdate(async () => { throw new Error("réseau"); }, "t", token), "retry");
  assertEquals(await sendPassUpdate(reply(200), "t", "pas-un-jeton"), "gone");
  assertEquals(seen.length, 6, "jeton invalide : rien n'est envoyé (ni l'envoi qui a levé une erreur)");
});

Deno.test("APNs : jeton ES256 de l'équipe, renouvelé après 50 minutes", async () => {
  const keys = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]) as CryptoKeyPair;
  const p8 = new Uint8Array(await crypto.subtle.exportKey("pkcs8", keys.privateKey));
  const label = "PRIVATE " + "KEY";
  const pem = `-----BEGIN ${label}-----\n${btoa(String.fromCharCode(...p8))}\n-----END ${label}-----`;
  let now = Date.UTC(2026, 11, 2);
  const auth = apnsTokenAuth("KEY1234567", "TEAM123456", pem, () => now);
  const a = await auth();
  assertMatch(a, /^bearer [\w-]+\.[\w-]+\.[\w-]+$/);
  const [h, p, s] = a.slice(7).split(".");
  assertEquals(JSON.parse(atob(h)), { alg: "ES256", kid: "KEY1234567" });
  assertEquals(JSON.parse(atob(p)), { iss: "TEAM123456", iat: now / 1000 });
  const sig = Uint8Array.from(atob(s.replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0));
  assert(await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, keys.publicKey, sig, new TextEncoder().encode(h + "." + p)));
  now += 10 * 60 * 1000;
  assertEquals(await auth(), a, "même jeton pendant 50 minutes");
  now += 41 * 60 * 1000;
  assert((await auth()) !== a);
});
