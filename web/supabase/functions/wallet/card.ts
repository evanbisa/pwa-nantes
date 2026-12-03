/**
 * Contenu de la carte de fidélité dans le Wallet, commun à Apple et Google : données lues dans la base
 * (public.wallet_pass_data), couleurs de la carte, textes en français.
 */
import { hexToRgb, MAX_STAMPS, type RGB, type StripSpec } from "./png.ts";

export interface Reward { at: number; label: string }
export interface PassData {
  serial: string;
  code: string;
  auth_token: string;
  apple: boolean;
  google: boolean;
  /** Dernière modification visible (millisecondes depuis 1970). */
  changed_at: number;
  merchant: { id: string; name: string; address: string | null; lat: number | null; lng: number | null; published: boolean };
  card: {
    name: string; unit: "visit" | "point"; per_visit: number; per_euro: number; rewards: Reward[]; goal: number; welcome: number;
    daily_limit: boolean; reward_days: number | null; color: string; icon: string; terms: string; active: boolean; paused: boolean;
  };
  balance: number;
  visits: number;
  rewards_earned: number;
  next: { at: number; label: string; level: number; remaining: number } | null;
  available: { label: string; expires_at: string | null }[];
}

/** Couleurs des cartes (les mêmes que sur le site : LC.COLORS dans index.html). */
export const COLORS: Record<string, { bg: string; fg: string }> = {
  ink: { bg: "#1d2235", fg: "#ffffff" }, orange: { bg: "#ff5a36", fg: "#16213a" }, tomato: { bg: "#b5321c", fg: "#ffffff" },
  berry: { bg: "#a8215f", fg: "#ffffff" }, plum: { bg: "#5b3aa8", fg: "#ffffff" }, ocean: { bg: "#0b5e8a", fg: "#ffffff" },
  forest: { bg: "#1d6a46", fg: "#ffffff" }, espresso: { bg: "#4a2e22", fg: "#ffffff" }, gold: { bg: "#f0bf45", fg: "#16213a" },
};
export function colorsOf(key: string): { bg: RGB; fg: RGB; bgHex: string; dark: boolean } {
  const c = COLORS[key] ?? COLORS.ink;
  return { bg: hexToRgb(c.bg), fg: hexToRgb(c.fg), bgHex: c.bg, dark: c.fg === "#ffffff" };
}
/** Couleur des intitulés : le texte, un peu fondu dans le fond (contraste conservé). */
export function labelRgb(bg: RGB, fg: RGB): RGB {
  return [0, 1, 2].map((i) => Math.round(fg[i] * 0.78 + bg[i] * 0.22)) as RGB;
}
export const cssRgb = (c: RGB) => `rgb(${c[0]}, ${c[1]}, ${c[2]})`;

export const unitWord = (unit: "visit" | "point", n: number) => (unit === "visit" ? "tampon" : "point") + (Math.abs(n) > 1 ? "s" : "");
export const plural = (n: number, word: string) => `${n} ${word}${Math.abs(n) > 1 ? "s" : ""}`;

/** Code de la carte, lisible sous le QR code : 4 groupes de 5 caractères. */
export const formatCode = (code: string) => code.replace(/(.{5})(?=.)/g, "$1 ");

/** « 1 tampon par passage », « 10 points par passage et 1 point par euro dépensé »… */
export function earnText(card: PassData["card"]): string {
  if (card.unit === "visit") return "1 tampon par passage";
  const parts: string[] = [];
  if (card.per_visit > 0) parts.push(`${plural(card.per_visit, "point")} par passage`);
  if (card.per_euro > 0) parts.push(`${plural(card.per_euro, "point")} par euro dépensé`);
  return parts.join(" et ");
}

export function rewardsText(card: PassData["card"]): string {
  return card.rewards.map((r) => `${r.at} ${unitWord(card.unit, r.at)} : ${r.label}`).join("\n");
}

const dateFr = (iso: string) => new Date(iso).toLocaleDateString("fr-FR", { day: "numeric", month: "long", year: "numeric", timeZone: "Europe/Paris" });

/** Carte arrêtée, en pause, ou restaurant retiré de FlashMiam : message affiché à la place de l'objectif. */
export function statusOf(d: PassData): { label: string; value: string } | null {
  if (!d.merchant.published) return { label: "Carte indisponible", value: "Ce restaurant n'est plus sur FlashMiam" };
  if (!d.card.active) return { label: "Carte arrêtée", value: "Le restaurant n'ajoute plus de " + unitWord(d.card.unit, 2) };
  if (d.card.paused) return { label: "Carte en pause", value: "Aucun " + unitWord(d.card.unit, 1) + " ajouté pour le moment" };
  return null;
}

export function availableText(d: PassData): string {
  return d.available.map((r) => r.label + (r.expires_at ? ` (jusqu'au ${dateFr(r.expires_at)})` : "")).join("\n");
}

export function howText(d: PassData): string {
  const c = d.card;
  let s = `Montrez ce QR code en caisse à chaque passage : ${earnText(c)}.`;
  if (c.daily_limit) s += " Un passage compté par jour au plus.";
  if (c.reward_days) s += ` Une récompense gagnée reste valable ${c.reward_days} jours : demandez-la en caisse.`;
  else s += " Une récompense gagnée se demande en caisse.";
  return s;
}

export function privacyText(unit: "visit" | "point"): string {
  return `Retirer la carte du Wallet n'efface pas vos ${unitWord(unit, 2)} : ils restent dans votre compte FlashMiam. `
    + "La carte vous est proposée près du restaurant par votre téléphone lui-même : FlashMiam ne reçoit pas votre position.";
}

/** Lien vers la carte dans FlashMiam (onglet Fidélité de la fiche du restaurant). */
export function appLink(siteUrl: string, merchantId: string): string {
  return `${siteUrl.replace(/\/+$/, "")}/?r=${encodeURIComponent(merchantId)}&t=loyalty`;
}

/** Dessin de la bande : tampons (jusqu'à 20 cases) ou barre de progression. */
export function stripSpec(d: PassData): StripSpec {
  const { bg, fg } = colorsOf(d.card.color);
  return { bg, fg, unit: d.card.unit, balance: d.balance, goal: d.card.goal, marks: d.card.rewards.map((r) => r.at) };
}
/** La bande montre-t-elle le solde en texte (barre) plutôt qu'en tampons ? */
export const stripIsBar = (d: PassData) => d.card.unit === "point" || d.card.goal > MAX_STAMPS;
