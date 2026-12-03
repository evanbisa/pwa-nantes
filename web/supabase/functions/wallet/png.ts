/**
 * Images PNG dessinées par le serveur, sans dépendance : la bande de tampons de la carte Wallet.
 * Formes lissées (distance au bord, sur-échantillonnage pour l'étoile) puis encodage PNG (RGBA 8 bits, zlib natif).
 */
import { type Bytes, concat, crc32 } from "./zip.ts";

export type RGB = [number, number, number];

export function hexToRgb(hex: string): RGB {
  const m = /^#?([0-9a-f]{2})([0-9a-f]{2})([0-9a-f]{2})$/i.exec(hex);
  if (!m) throw new Error("Couleur invalide : " + hex);
  return [parseInt(m[1], 16), parseInt(m[2], 16), parseInt(m[3], 16)];
}

// ----- Encodage PNG -----
async function zlib(data: Bytes): Promise<Bytes> {
  const stream = new Blob([data]).stream().pipeThrough(new CompressionStream("deflate"));
  return new Uint8Array(await new Response(stream).arrayBuffer());
}
function chunk(type: string, data: Uint8Array): Uint8Array {
  const out = new Uint8Array(12 + data.length);
  const v = new DataView(out.buffer);
  v.setUint32(0, data.length);
  out.set(new TextEncoder().encode(type), 4);
  out.set(data, 8);
  v.setUint32(8 + data.length, crc32(out.subarray(4, 8 + data.length)));
  return out;
}
export async function encodePng(width: number, height: number, rgba: Uint8Array): Promise<Bytes> {
  if (rgba.length !== width * height * 4) throw new Error("PNG : taille incohérente");
  const raw = new Uint8Array(height * (width * 4 + 1));
  for (let y = 0; y < height; y++) raw.set(rgba.subarray(y * width * 4, (y + 1) * width * 4), y * (width * 4 + 1) + 1);   // filtre 0
  const ihdr = new Uint8Array(13);
  const v = new DataView(ihdr.buffer);
  v.setUint32(0, width);
  v.setUint32(4, height);
  ihdr.set([8, 6, 0, 0, 0], 8);   // 8 bits, RGBA, deflate, filtre standard, non entrelacé
  return concat([
    Uint8Array.of(0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a),
    chunk("IHDR", ihdr),
    chunk("IDAT", await zlib(raw)),
    chunk("IEND", new Uint8Array(0)),
  ]);
}

// ----- Dessin -----
const clamp01 = (x: number) => (x < 0 ? 0 : x > 1 ? 1 : x);

export class Canvas {
  readonly data: Bytes;
  constructor(readonly width: number, readonly height: number, bg: RGB) {
    this.data = new Uint8Array(width * height * 4);
    for (let i = 0; i < width * height; i++) this.data.set([bg[0], bg[1], bg[2], 255], i * 4);
  }
  /** Peint `color` (opacité `alpha`) là où `coverage(x, y)` (centre du pixel) est non nul, dans le cadre donné. */
  paint(x0: number, y0: number, x1: number, y1: number, color: RGB, alpha: number, coverage: (x: number, y: number) => number) {
    const ax = Math.max(0, Math.floor(x0)), ay = Math.max(0, Math.floor(y0));
    const bx = Math.min(this.width, Math.ceil(x1)), by = Math.min(this.height, Math.ceil(y1));
    for (let y = ay; y < by; y++) {
      for (let x = ax; x < bx; x++) {
        const a = clamp01(coverage(x + 0.5, y + 0.5)) * alpha;
        if (a <= 0) continue;
        const i = (y * this.width + x) * 4;
        for (let k = 0; k < 3; k++) this.data[i + k] = Math.round(this.data[i + k] * (1 - a) + color[k] * a);
      }
    }
  }
  disc(cx: number, cy: number, r: number, color: RGB, alpha = 1) {
    this.paint(cx - r - 1, cy - r - 1, cx + r + 1, cy + r + 1, color, alpha, (x, y) => 0.5 - (Math.hypot(x - cx, y - cy) - r));
  }
  ring(cx: number, cy: number, r: number, w: number, color: RGB, alpha = 1) {
    this.paint(cx - r - w, cy - r - w, cx + r + w, cy + r + w, color, alpha, (x, y) => 0.5 - (Math.abs(Math.hypot(x - cx, y - cy) - r) - w / 2));
  }
  /** Trait épais à bouts ronds passant par les points donnés (une seule couche, sans double opacité aux jointures). */
  polyline(points: [number, number][], w: number, color: RGB, alpha = 1) {
    const xs = points.map((p) => p[0]), ys = points.map((p) => p[1]);
    this.paint(Math.min(...xs) - w, Math.min(...ys) - w, Math.max(...xs) + w, Math.max(...ys) + w, color, alpha, (x, y) => {
      let d = Infinity;
      for (let i = 0; i < points.length - 1; i++) d = Math.min(d, segmentDistance(x, y, points[i], points[i + 1]));
      return 0.5 - (d - w / 2);
    });
  }
  roundRect(x: number, y: number, w: number, h: number, r: number, color: RGB, alpha = 1) {
    const cx = x + w / 2, cy = y + h / 2;
    this.paint(x - 1, y - 1, x + w + 1, y + h + 1, color, alpha, (px, py) => {
      const qx = Math.abs(px - cx) - (w / 2 - r), qy = Math.abs(py - cy) - (h / 2 - r);
      const d = Math.hypot(Math.max(qx, 0), Math.max(qy, 0)) + Math.min(Math.max(qx, qy), 0) - r;
      return 0.5 - d;
    });
  }
  /** Contour d'un rectangle à coins arrondis (épaisseur w, centré sur le bord). */
  roundRectRing(x: number, y: number, w: number, h: number, r: number, lw: number, color: RGB, alpha = 1) {
    const cx = x + w / 2, cy = y + h / 2;
    this.paint(x - lw - 1, y - lw - 1, x + w + lw + 1, y + h + lw + 1, color, alpha, (px, py) => {
      const qx = Math.abs(px - cx) - (w / 2 - r), qy = Math.abs(py - cy) - (h / 2 - r);
      const d = Math.hypot(Math.max(qx, 0), Math.max(qy, 0)) + Math.min(Math.max(qx, qy), 0) - r;
      return 0.5 - (Math.abs(d) - lw / 2);
    });
  }
  /** Polygone plein (sur-échantillonnage 4 × 4). */
  polygon(pts: [number, number][], color: RGB, alpha = 1) {
    const xs = pts.map((p) => p[0]), ys = pts.map((p) => p[1]);
    this.paint(Math.min(...xs) - 1, Math.min(...ys) - 1, Math.max(...xs) + 1, Math.max(...ys) + 1, color, alpha, (x, y) => {
      let n = 0;
      for (let sy = 0; sy < 4; sy++) for (let sx = 0; sx < 4; sx++) if (inside(pts, x - 0.5 + (sx + 0.5) / 4, y - 0.5 + (sy + 0.5) / 4)) n++;
      return n / 16;
    });
  }
  /** Étoile à cinq branches. */
  star(cx: number, cy: number, r: number, color: RGB, alpha = 1) {
    const pts: [number, number][] = [];
    for (let i = 0; i < 10; i++) {
      const a = -Math.PI / 2 + (i * Math.PI) / 5, rr = i % 2 ? r * 0.45 : r;
      pts.push([cx + rr * Math.cos(a), cy + rr * Math.sin(a)]);
    }
    this.polygon(pts, color, alpha);
  }
  /** Cœur (courbe classique x = 16 sin³ t, y = 13 cos t − 5 cos 2t − 2 cos 3t − cos 4t), inscrit dans un cercle de rayon r. */
  heart(cx: number, cy: number, r: number, color: RGB, alpha = 1) {
    const pts: [number, number][] = [];
    const k = r / 17;
    for (let i = 0; i < 64; i++) {
      const t = (i / 64) * 2 * Math.PI;
      pts.push([cx + k * 16 * Math.sin(t) ** 3, cy - k * (13 * Math.cos(t) - 5 * Math.cos(2 * t) - 2 * Math.cos(3 * t) - Math.cos(4 * t)) + k * 1.5]);
    }
    this.polygon(pts, color, alpha);
  }
  png(): Promise<Bytes> {
    return encodePng(this.width, this.height, this.data);
  }
}

function segmentDistance(x: number, y: number, a: [number, number], b: [number, number]): number {
  const dx = b[0] - a[0], dy = b[1] - a[1];
  const t = clamp01(((x - a[0]) * dx + (y - a[1]) * dy) / (dx * dx + dy * dy || 1));
  return Math.hypot(x - (a[0] + t * dx), y - (a[1] + t * dy));
}
function inside(pts: [number, number][], x: number, y: number): boolean {
  let c = false;
  for (let i = 0, j = pts.length - 1; i < pts.length; j = i++) {
    const [xi, yi] = pts[i], [xj, yj] = pts[j];
    if ((yi > y) !== (yj > y) && x < ((xj - xi) * (y - yi)) / (yj - yi) + xi) c = !c;
  }
  return c;
}

// ----- Bande de la carte de fidélité -----
export interface StripSpec {
  bg: RGB;
  fg: RGB;
  /** Tampons (une case par visite) ou points (barre de progression). */
  unit: "visit" | "point";
  balance: number;
  goal: number;
  /** Paliers intermédiaires et objectif (valeurs « at » de la carte). */
  marks: number[];
  /** Tampon gagné : coche (l'icône de la carte, un emoji, ne se dessine pas ici), étoile, cœur ou plein ; rond ou carré. */
  stamp?: "icon" | "check" | "star" | "heart" | "dot";
  shape?: "round" | "square";
  /** Barre de progression même pour une carte à tampons. */
  bar?: boolean;
}
export const STAMPS = ["icon", "check", "star", "heart", "dot"] as const;
/** Largeur et hauteur de la bande (en points), selon Apple pour une carte de magasin ; Google : 1032 × 336 pixels. */
export const STRIP = { width: 375, height: 123 };
/** Les cartes à tampons de plus de 20 cases sont dessinées en barre, comme les cartes à points. */
export const MAX_STAMPS = 20;

export function stampsLayout(goal: number) {
  return goal <= MAX_STAMPS ? { rows: goal <= 10 ? 1 : 2, cols: goal <= 10 ? goal : Math.ceil(goal / 2) } : null;
}

/** Dessine la bande à l'échelle donnée (1, 2, 3 pour Apple), ou à une taille imposée (Google). */
export function drawStrip(spec: StripSpec, scale: number, size = { width: STRIP.width * scale, height: STRIP.height * scale }): Canvas {
  const c = new Canvas(size.width, size.height, spec.bg);
  const s = scale;
  const balance = Math.max(0, Math.min(spec.balance, spec.goal));
  const marks = new Set(spec.marks);
  const layout = spec.unit === "visit" && !spec.bar ? stampsLayout(spec.goal) : null;
  const square = spec.shape === "square";
  const pad = 16 * s;
  if (layout) {
    const gap = 8 * s;
    const d = Math.min(30 * s, (size.width - 2 * pad - (layout.cols - 1) * gap) / layout.cols, (size.height - 2 * 12 * s - (layout.rows - 1) * gap) / layout.rows);
    const gridW = layout.cols * d + (layout.cols - 1) * gap, gridH = layout.rows * d + (layout.rows - 1) * gap;
    const x0 = (size.width - gridW) / 2, y0 = (size.height - gridH) / 2;
    for (let i = 0; i < spec.goal; i++) {
      const row = Math.floor(i / layout.cols), col = i % layout.cols;
      const cx = x0 + col * (d + gap) + d / 2, cy = y0 + row * (d + gap) + d / 2, r = d / 2;
      if (i < balance) {
        if (square) c.roundRect(cx - r, cy - r, d, d, r * 0.3, spec.fg);
        else c.disc(cx, cy, r, spec.fg);
        const stamp = spec.stamp ?? "check";
        if (stamp === "star") c.star(cx, cy, r * 0.62, spec.bg);
        else if (stamp === "heart") c.heart(cx, cy, r * 0.6, spec.bg);
        else if (stamp !== "dot") {
          c.polyline([[cx - r * 0.42, cy + r * 0.02], [cx - r * 0.12, cy + r * 0.32], [cx + r * 0.44, cy - r * 0.3]], Math.max(1.6 * s, d * 0.1), spec.bg);
        }
      } else {
        const w = Math.max(1.4 * s, d * 0.07);
        if (square) c.roundRectRing(cx - r + w / 2, cy - r + w / 2, d - w, d - w, r * 0.3, w, spec.fg, 0.5);
        else c.ring(cx, cy, r - w / 2, w, spec.fg, 0.5);
        if (marks.has(i + 1)) c.star(cx, cy, r * 0.5, spec.fg, 0.7);
      }
    }
  } else {
    // Barre de progression en bas de la bande (le solde s'affiche au-dessus, en texte)
    const h = 10 * s, y = size.height - 34 * s, w = size.width - 2 * pad;
    c.roundRect(pad, y, w, h, h / 2, spec.fg, 0.25);
    if (balance > 0) c.roundRect(pad, y, Math.max(h, (w * balance) / spec.goal), h, h / 2, spec.fg);
    for (const at of spec.marks) {
      const cx = pad + (w * at) / spec.goal - (at === spec.goal ? 9 * s : 0), cy = y + h / 2, r = 9 * s;
      const reached = balance >= at;
      c.disc(cx, cy, r, reached ? spec.fg : spec.bg);
      if (!reached) c.ring(cx, cy, r - s, 2 * s, spec.fg, 0.6);
      c.star(cx, cy, r * 0.62, reached ? spec.bg : spec.fg, reached ? 1 : 0.7);
    }
  }
  return c;
}
