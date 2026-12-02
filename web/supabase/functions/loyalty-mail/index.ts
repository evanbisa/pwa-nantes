/**
 * Edge Function « loyalty-mail » (Supabase) : envoie les relances des cartes de fidélité (e-mail + alertes push).
 * Déclenchée toutes les 15 minutes par pg_cron (voir web/supabase/manual/loyalty_mail_schedule.sql).
 * Secrets (Supabase › Edge Functions › Secrets, jamais dans le code), un seul des deux :
 *   BREVO_API_KEY (Brevo, offre gratuite 300 e-mails/jour) ou RESEND_API_KEY (Resend) ;
 *   MAIL_FROM (facultatif) : expéditeur, par défaut « FlashMiam <fidelite@flashmiam.fr> » (domaine à valider chez le service).
 *   SITE_URL (facultatif) : adresse du site dans les e-mails, par défaut https://flashmiam.fr
 * Sans clé : les relances partent en notification dans l'appli seulement.
 * verify_jwt = false : appel authentifié par le jeton de la tâche planifiée (ou jeton de désinscription).
 */
import { createClient } from "npm:@supabase/supabase-js@2.118.0";
import { handle, type Deps, type Mail, type MailRow } from "./handler.ts";

const url = Deno.env.get("SUPABASE_URL")!;
const secretKey = (() => {
  try {
    const keys = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}");
    if (keys.default) return keys.default as string;
  } catch { /* ancien format */ }
  return Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
})();
const admin = createClient(url, secretKey, { auth: { persistSession: false, autoRefreshToken: false } });
const BREVO = Deno.env.get("BREVO_API_KEY") ?? "";
const RESEND = Deno.env.get("RESEND_API_KEY") ?? "";
const FROM = Deno.env.get("MAIL_FROM") ?? "FlashMiam <fidelite@flashmiam.fr>";
const fromParts = FROM.match(/^\s*(.*?)\s*<([^>]+)>\s*$/) ?? [FROM, "FlashMiam", FROM];

async function post(endpoint: string, headers: Record<string, string>, body: unknown) {
  const res = await fetch(endpoint, { method: "POST", headers: { "Content-Type": "application/json", Accept: "application/json", ...headers },
    body: JSON.stringify(body), signal: AbortSignal.timeout(10000) });
  if (!res.ok) throw new Error(`HTTP ${res.status} ${(await res.text()).slice(0, 150)}`);
}
const send: Deps["send"] = BREVO
  ? (m: Mail) => post("https://api.brevo.com/v3/smtp/email", { "api-key": BREVO }, {
    sender: { name: fromParts[1] || "FlashMiam", email: fromParts[2] }, to: [{ email: m.to, ...(m.toName ? { name: m.toName } : {}) }],
    subject: m.subject, htmlContent: m.html, textContent: m.text, headers: m.headers,
  })
  : RESEND
  ? (m: Mail) => post("https://api.resend.com/emails", { Authorization: `Bearer ${RESEND}` }, {
    from: FROM, to: [m.to], subject: m.subject, html: m.html, text: m.text, headers: m.headers,
  })
  : null;

const deps: Deps = {
  async checkToken(token) {
    const { data, error } = await admin.rpc("check_cron_token", { p_token: token });
    if (error) throw error;
    return data === true;
  },
  async claim(limit, notifyOnly) {
    const { data, error } = await admin.rpc("claim_loyalty_mails", { p_limit: limit, p_notify_only: notifyOnly });
    if (error) throw error;
    return (data ?? []) as MailRow[];
  },
  async finish(id, ok, err) {
    const { error } = await admin.rpc("finish_loyalty_mail", { p_id: id, p_ok: ok, p_error: err ?? null });
    if (error) throw error;
  },
  async unsubscribe(token) {
    const { data, error } = await admin.rpc("loyalty_unsubscribe", { p_token: token });
    if (error) throw error;
    return data === true;
  },
  send,
  async push() {
    await fetch(`${url}/functions/v1/send-push`, { method: "POST", headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ action: "send" }), signal: AbortSignal.timeout(20000) });
  },
  siteUrl: (Deno.env.get("SITE_URL") ?? "https://flashmiam.fr").replace(/\/$/, ""),
  functionUrl: `${url}/functions/v1/loyalty-mail`,
};

Deno.serve((req) => handle(req, deps));
