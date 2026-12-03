/**
 * Couleurs des cartes de fidélité, communes au site (LC.COLORS dans index.html), aux e-mails (loyalty-mail) et au
 * Wallet (wallet). Couleur libre (« custom ») : texte blanc ou encre, le plus lisible des deux, comme la base
 * (private.loyalty_fg, contraste WCAG d'au moins 4,5:1).
 */
export const INK = "#16213a";
export const CARD_COLORS: Record<string, { bg: string; fg: string }> = {
  ink: { bg: "#1d2235", fg: "#ffffff" }, orange: { bg: "#ff5a36", fg: INK }, tomato: { bg: "#b5321c", fg: "#ffffff" },
  berry: { bg: "#a8215f", fg: "#ffffff" }, plum: { bg: "#5b3aa8", fg: "#ffffff" }, ocean: { bg: "#0b5e8a", fg: "#ffffff" },
  forest: { bg: "#1d6a46", fg: "#ffffff" }, espresso: { bg: "#4a2e22", fg: "#ffffff" }, gold: { bg: "#f0bf45", fg: INK },
};
export const HEX = /^#[0-9a-f]{6}$/i;

/** Luminance relative (WCAG 2) d'une couleur « #rrggbb ». */
export function luminance(hex: string): number {
  const ch = [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16) / 255)
    .map((c) => (c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4));
  return 0.2126 * ch[0] + 0.7152 * ch[1] + 0.0722 * ch[2];
}

/** Texte lisible sur une couleur libre : blanc ou encre ; null si aucun des deux n'atteint 4,5:1. */
export function fgFor(bg: string): string | null {
  if (!HEX.test(bg)) return null;
  const l = luminance(bg);
  const white = 1.05 / (l + 0.05), ink = (l + 0.05) / (luminance(INK) + 0.05);
  if (Math.max(white, ink) < 4.5) return null;
  return white >= ink ? "#ffffff" : INK;
}

/** Fond et texte d'une carte (couleur de la liste, ou couleur libre valable ; sinon l'encre). */
export function cardColors(card: { color: string; bg?: string | null }): { bg: string; fg: string } {
  if (card.color === "custom" && card.bg && fgFor(card.bg)) return { bg: card.bg.toLowerCase(), fg: fgFor(card.bg)! };
  return Object.hasOwn(CARD_COLORS, card.color) ? CARD_COLORS[card.color] : CARD_COLORS.ink;
}
