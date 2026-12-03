/**
 * Carte Apple Wallet (.pkpass) : pass.json, images, manifest.json (empreintes SHA-1), signature PKCS #7, archive ZIP.
 * Format : « Wallet Passes » d'Apple (carte de magasin, storeCard). Le QR code porte le code fixe de la carte, lu par
 * le scanner du restaurateur (public.redeem_wallet_code).
 */
import { ASSETS } from "./assets.ts";
import { appLink, availableText, colorsOf, cssRgb, expiryDate, formatCode, howText, labelRgb, type PassData, privacyText,
  rewardsText, statusOf, stripIsBar, stripSpec, unitWord } from "./card.ts";
import { signDetached } from "./cms.ts";
import { drawStrip } from "./png.ts";
import { type Bytes, zip } from "./zip.ts";

export interface AppleConfig {
  passTypeId: string;
  teamId: string;
  /** Certificat « Pass Type ID » (DER), certificats intermédiaires d'Apple (WWDR, DER) et clé privée du certificat. */
  signerCert: Uint8Array;
  chain: Uint8Array[];
  key: CryptoKey;
  /** Adresse du service de mise à jour (la fonction « wallet »), sans « / » final. */
  webServiceURL: string;
  siteUrl: string;
}

type Field = Record<string, unknown> & { key: string; label?: string; value: string | number };

export function passJson(d: PassData, cfg: Pick<AppleConfig, "passTypeId" | "teamId" | "webServiceURL" | "siteUrl">) {
  const { bg, fg } = colorsOf(d.card);
  const c = d.card;
  const units = unitWord(c.unit, 2);
  const status = statusOf(d);

  const header: Field[] = [{
    key: "balance", label: units.toUpperCase(), value: `${d.balance} / ${c.goal}`,
    changeMessage: units[0].toUpperCase() + units.slice(1) + " : %@", textAlignment: "PKTextAlignmentRight",
  }];
  const primary: Field[] = stripIsBar(d) ? [{ key: "progress", label: `${units} sur ${c.goal}`, value: d.balance }] : [];
  // Carte de magasin avec QR code carré : 4 champs au plus entre « secondary » et « auxiliary »
  const fields: Field[] = [];
  if (status) fields.push({ key: "status", label: status.label.toUpperCase(), value: status.value });
  if (d.available.length) {
    fields.push({
      key: "reward", label: d.available.length > 1 ? "RÉCOMPENSES À DEMANDER" : "RÉCOMPENSE À DEMANDER",
      value: d.available.map((r) => r.label).join(" · "), changeMessage: "Récompense gagnée : %@",
    });
  }
  if (d.next && d.card.active && d.merchant.published) {   // carte en pause : l'objectif reste affiché
    fields.push({ key: "next", label: "PROCHAINE RÉCOMPENSE", value: d.next.label });
    fields.push({ key: "remaining", label: "ENCORE", value: `${d.next.remaining} ${unitWord(c.unit, d.next.remaining)}` });
  }
  const until = expiryDate(d);
  if (until && !status) fields.push({ key: "expires", label: `${units.toUpperCase()} JUSQU'AU`, value: until, changeMessage: "Remise à zéro le %@" });
  const secondary = fields.slice(0, 2), auxiliary = fields.slice(2, 4);

  const back: Field[] = [
    { key: "how", label: "Comment ça marche", value: howText(d) },
    { key: "rewards", label: "Récompenses", value: rewardsText(c) },
  ];
  if (d.available.length) back.push({ key: "available", label: "À demander en caisse", value: availableText(d) });
  back.push({ key: "stats", label: "Vos passages", value: `${d.visits} passage${d.visits > 1 ? "s" : ""} · ${d.rewards_earned} récompense${d.rewards_earned > 1 ? "s" : ""} gagnée${d.rewards_earned > 1 ? "s" : ""}` });
  if (c.terms.trim()) back.push({ key: "terms", label: "Conditions du restaurant", value: c.terms.trim() });
  if (d.merchant.address) back.push({ key: "address", label: "Adresse", value: d.merchant.address });
  back.push({ key: "app", label: "Votre carte dans FlashMiam", value: appLink(cfg.siteUrl, d.merchant.id) });
  back.push({ key: "code", label: "Code de la carte", value: formatCode(d.code) });
  back.push({ key: "privacy", label: "Vos données", value: privacyText(c.unit) });

  const pass: Record<string, unknown> = {
    formatVersion: 1,
    passTypeIdentifier: cfg.passTypeId,
    teamIdentifier: cfg.teamId,
    serialNumber: d.serial,
    authenticationToken: d.auth_token,
    webServiceURL: cfg.webServiceURL,
    organizationName: "FlashMiam",
    description: `Carte de fidélité ${d.merchant.name}`,
    logoText: d.merchant.name,
    backgroundColor: cssRgb(bg),
    foregroundColor: cssRgb(fg),
    labelColor: cssRgb(labelRgb(bg, fg)),
    sharingProhibited: true,
    barcodes: [{ format: "PKBarcodeFormatQR", message: d.code, messageEncoding: "iso-8859-1", altText: formatCode(d.code) }],
    storeCard: { headerFields: header, primaryFields: primary, secondaryFields: secondary, auxiliaryFields: auxiliary, backFields: back },
  };
  if (typeof d.merchant.lat === "number" && typeof d.merchant.lng === "number" && !status) {
    pass.locations = [{ latitude: d.merchant.lat, longitude: d.merchant.lng, relevantText: `${d.merchant.name} est tout près : montrez votre carte.` }];
  }
  return pass;
}

const hex = (b: ArrayBuffer) => [...new Uint8Array(b)].map((x) => x.toString(16).padStart(2, "0")).join("");

/** Fichiers de la carte (avant manifeste et signature). */
export async function passFiles(d: PassData, cfg: AppleConfig): Promise<Record<string, Bytes>> {
  const { dark } = colorsOf(d.card);
  const logo = dark ? "logo_light" : "logo_dark";
  const spec = stripSpec(d);
  const files: Record<string, Bytes> = {
    "pass.json": new TextEncoder().encode(JSON.stringify(passJson(d, cfg))),
    "icon.png": ASSETS.icon_1, "icon@2x.png": ASSETS.icon_2, "icon@3x.png": ASSETS.icon_3,
    "logo.png": ASSETS[`${logo}_1`], "logo@2x.png": ASSETS[`${logo}_2`], "logo@3x.png": ASSETS[`${logo}_3`],
  };
  for (const [name, scale] of [["strip.png", 1], ["strip@2x.png", 2], ["strip@3x.png", 3]] as const) {
    files[name] = await drawStrip(spec, scale).png();
  }
  return files;
}

/** Carte signée, prête à être servie (type application/vnd.apple.pkpass). */
export async function buildPkpass(d: PassData, cfg: AppleConfig, now = new Date()): Promise<Bytes> {
  const files = await passFiles(d, cfg);
  const manifest: Record<string, string> = {};
  for (const [name, data] of Object.entries(files)) manifest[name] = hex(await crypto.subtle.digest("SHA-1", data));
  const manifestBytes = new TextEncoder().encode(JSON.stringify(manifest));
  const signature = await signDetached(manifestBytes, cfg.signerCert, cfg.chain, cfg.key, now);
  return zip([
    ...Object.entries(files).map(([name, data]) => ({ name, data })),
    { name: "manifest.json", data: manifestBytes },
    { name: "signature", data: signature },
  ], now);
}
