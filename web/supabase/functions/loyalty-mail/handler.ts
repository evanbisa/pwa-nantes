/**
 * Relances des cartes de fidélité : bienvenue, « plus que N », récompense gagnée, « vous nous manquez »,
 * expiration prochaine des tampons, anniversaire.
 *
 * La base décide de chaque relance (réglages du restaurateur, voir la migration loyalty_program) et la met en file ;
 * cette fonction, appelée par la tâche planifiée (pg_cron, jeton « x-cron-token » vérifié par la base), les prend
 * quand elles arrivent à échéance : la base vérifie qu'elles servent encore, rend l'objet et le texte (texte par
 * défaut ou rédigé par le restaurateur) et crée la notification dans l'appli, puis la fonction envoie l'e-mail (service Brevo ou Resend, clé dans les secrets) aux clients qui l'acceptent.
 * Sans service d'e-mail configuré, seules les notifications partent.
 *
 * Désinscription en un clic (norme RFC 8058, en-tête List-Unsubscribe) : POST ?unsubscribe=<jeton> ;
 * un GET (lien ouvert dans un navigateur) renvoie vers la page du site qui demande confirmation.
 */
import { cardColors } from "../_shared/card-colors.ts";
import { corsHeaders } from "../_shared/cors.ts";

export interface MailRow {
  id: string;
  kind: "welcome" | "near" | "reward" | "back" | "expiry" | "birthday";
  email: string;
  first_name: string | null;
  merchant_id: string;
  merchant_name: string;
  card: {
    name: string; unit: "visit" | "point"; goal: number; icon: string; color: string; bg?: string | null; terms?: string;
    stamp?: "icon" | "check" | "star" | "heart" | "dot"; shape?: "round" | "square"; layout?: "stamps" | "bar";
  };
  balance: number | null;
  remaining: number | null;
  reward: string | null;
  /** Objet et texte rendus par la base (lignes séparées par « \n »). */
  subject?: string;
  body?: string;
  note: string;
  unsubscribe: string;
}
export interface Mail { to: string; toName: string | null; subject: string; html: string; text: string; headers: Record<string, string> }
export interface Deps {
  checkToken(token: string): Promise<boolean>;
  /** Relances arrivées à échéance (notification déjà créée) ; notifyOnly : aucun e-mail ne sera envoyé. */
  claim(limit: number, notifyOnly: boolean): Promise<MailRow[]>;
  finish(id: string, ok: boolean, error?: string): Promise<void>;
  unsubscribe(token: string): Promise<boolean>;
  /** Envoi d'un e-mail ; null : aucun service d'e-mail configuré. */
  send: ((mail: Mail) => Promise<void>) | null;
  /** Alertes push des notifications qui viennent d'être créées. */
  push(): Promise<void>;
  siteUrl: string;
  functionUrl: string;
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

export const esc = (s: unknown) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]!);
const units = (row: MailRow, n: number) => (row.card.unit === "visit" ? "tampon" : "point") + (n > 1 ? "s" : "");

/** Tampons de la carte, comme sur le site : icône, coche, étoile, cœur ou plein ; cases vides rondes ou carrées. */
export function progressText(row: MailRow): string {
  const c = row.card;
  if (row.balance === null) return "";
  if (c.unit === "visit" && c.goal <= 20 && c.layout !== "bar") {
    const full = c.stamp === "check" ? "✓" : c.stamp === "star" ? "★" : c.stamp === "heart" ? "♥" : c.stamp === "dot"
      ? (c.shape === "square" ? "■" : "●") : c.icon;
    const empty = c.shape === "square" ? "□" : "○";
    return Array.from({ length: c.goal }, (_, i) => (i < (row.balance ?? 0) ? full : empty)).join(" ");
  }
  return `${row.balance} / ${c.goal} ${units(row, c.goal)}`;
}

/** Texte par défaut si la base n'en a pas rendu (ancienne version de la base). */
function fallback(row: MailRow): { subject: string; body: string } {
  const hello = row.first_name ? `Bonjour ${row.first_name},` : "Bonjour,";
  return {
    subject: `${row.merchant_name} : votre carte de fidélité`,
    body: `${hello}\nVotre carte « ${row.card.name} » vous attend${row.reward ? ` : ${row.reward}` : ""}.`,
  };
}

/** Objet, texte et HTML de la relance (français, vouvoiement). */
export function compose(row: MailRow, siteUrl: string, functionUrl: string): Mail {
  const def = row.subject && row.body ? { subject: row.subject, body: row.body } : fallback(row);
  const subject = def.subject.replace(/\s+/g, " ").trim();
  const paragraphs = def.body.split(/\n+/).map((p) => p.trim()).filter(Boolean);
  const cardUrl = `${siteUrl}/?r=${encodeURIComponent(row.merchant_id)}&t=loyalty`;
  const stopUrl = `${siteUrl}/?emails=stop&t=${encodeURIComponent(row.unsubscribe)}`;
  const progress = progressText(row);
  const { bg, fg } = cardColors(row.card);
  const note = row.note.trim();

  const text = [paragraphs.join("\n\n"), note ? `\n« ${note} » — ${row.merchant_name}` : "", "", `Voir ma carte : ${cardUrl}`, "",
    `Vous recevez cet e-mail car vous avez une carte de fidélité chez ${row.merchant_name} sur FlashMiam.`,
    `Ne plus recevoir ces e-mails : ${stopUrl}`].join("\n");
  const html = `<!doctype html><html lang="fr"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>${esc(subject)}</title></head>
<body style="margin:0;padding:0;background:#eef0f4;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Helvetica,Arial,sans-serif;color:#16213a">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#eef0f4"><tr><td align="center" style="padding:24px 12px">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:520px;background:#ffffff;border-radius:18px">
<tr><td style="padding:24px 24px 8px;font-size:15px;font-weight:600">FlashMiam</td></tr>
${paragraphs.map((p, i) => `<tr><td style="padding:${i ? 0 : 8}px 24px ${i === paragraphs.length - 1 ? 16 : 8}px;font-size:17px;line-height:24px">${esc(p)}</td></tr>`).join("\n")}
<tr><td style="padding:0 24px"><table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:${bg};color:${fg};border-radius:16px">
<tr><td style="padding:18px 20px 4px;font-size:13px;opacity:.85">${esc(row.merchant_name)}</td></tr>
<tr><td style="padding:0 20px;font-size:22px;font-weight:700;line-height:28px">${esc(row.card.icon)} ${esc(row.card.name)}</td></tr>
<tr><td style="padding:12px 20px 18px;font-size:18px;letter-spacing:2px">${esc(progress)}</td></tr></table></td></tr>
${note ? `<tr><td style="padding:16px 24px 0;font-size:15px;line-height:22px;color:#4a5670">« ${esc(note)} »<br>— ${esc(row.merchant_name)}</td></tr>` : ""}
<tr><td style="padding:20px 24px 24px"><a href="${esc(cardUrl)}" style="display:inline-block;background:#ff4d2e;color:#16213a;font-weight:600;font-size:17px;text-decoration:none;padding:13px 22px;border-radius:12px">Voir ma carte</a></td></tr>
</table>
<p style="max-width:520px;margin:16px auto 0;font-size:12px;line-height:18px;color:#67728a">Vous recevez cet e-mail car vous avez une carte de fidélité chez ${esc(row.merchant_name)} sur FlashMiam.<br><a href="${esc(stopUrl)}" style="color:#67728a">Ne plus recevoir ces e-mails</a></p>
</td></tr></table></body></html>`;
  return {
    to: row.email, toName: row.first_name, subject, html, text,
    headers: {
      "List-Unsubscribe": `<${functionUrl}?unsubscribe=${encodeURIComponent(row.unsubscribe)}>`,
      "List-Unsubscribe-Post": "List-Unsubscribe=One-Click",
    },
  };
}

export async function handle(req: Request, deps: Deps): Promise<Response> {
  const url = new URL(req.url);
  const json = (status: number, body: unknown, extra: Record<string, string> = {}) =>
    new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json; charset=utf-8", ...extra } });

  // Désinscription en un clic (messagerie) ou depuis la page du site
  const stop = url.searchParams.get("unsubscribe");
  if (stop !== null || req.method === "OPTIONS") {
    const cors = corsHeaders(req.headers.get("Origin"));
    if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
    if (!UUID.test(stop ?? "")) return json(400, { error: "invalid" }, cors);
    if (req.method === "GET") return new Response(null, { status: 303, headers: { Location: `${deps.siteUrl}/?emails=stop&t=${stop}` } });
    if (req.method !== "POST") return json(405, { error: "method" });
    try {
      return json(200, { ok: await deps.unsubscribe(stop!) }, cors);
    } catch (e) {
      console.error("loyalty-mail : désinscription", e instanceof Error ? e.message : e);
      return json(500, { error: "retry" }, cors);
    }
  }

  if (req.method !== "POST") return json(405, { error: "method" });
  const token = req.headers.get("x-cron-token") ?? "";
  if (!token || !(await deps.checkToken(token))) return json(401, { error: "unauthorized" });

  const notifyOnly = !deps.send;
  let sent = 0, failed = 0, total = 0;
  try {
    const rows = await deps.claim(50, notifyOnly);
    total = rows.length;
    for (const row of rows) {
      try {
        await deps.send!(compose(row, deps.siteUrl, deps.functionUrl));
        await deps.finish(row.id, true);
        sent++;
      } catch (e) {
        failed++;
        await deps.finish(row.id, false, (e instanceof Error ? e.message : String(e)).slice(0, 200));
      }
    }
    await deps.push().catch((e) => console.warn("loyalty-mail : alertes push", e instanceof Error ? e.message : e));
  } catch (e) {
    console.error("loyalty-mail :", e instanceof Error ? e.message : e);
    return json(500, { error: "retry" });
  }
  return json(200, { emails: notifyOnly ? "non configuré" : "ok", claimed: total, sent, failed });
}
