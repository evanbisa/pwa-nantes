/**
 * Abonnement du restaurateur connecté, payé sur Whop :
 *   POST { action: "checkout", plan: "essentiel" | "premium", period: "month" | "year", return_url }
 *        → 200 { url }  page de paiement Whop (le retour se fait sur return_url, une adresse du site)
 *   POST { action: "checkout", plan: "fidelite", period: "month", return_url }
 *        → 200 { url }  page de paiement de l'option « Carte de fidélité » (son propre tarif Whop, abonnement à part ;
 *                       réservée aux restaurateurs dont l'abonnement principal est en cours)
 *   POST { action: "cancel" }  → 200 { subscription }  résiliation à la fin de la période déjà payée (jamais immédiate)
 *   POST { action: "resume" }  → 200 { subscription }  annule une résiliation programmée
 *   (cancel / resume avec addon: "loyalty" : la même chose pour l'option « Carte de fidélité »)
 * L'abonnement est enregistré par la fonction whop-webhook, à la confirmation du paiement par Whop.
 * Refus : { error, message } (400 demande, 401 non connecté, 403 inscription incomplète, 404 aucun abonnement,
 * 409 déjà abonné ou paiement pas encore ouvert, 502 Whop indisponible, 503 configuration incomplète).
 */
import { subscriptionPatch, WhopError, type SubscriptionPatch, type WhopMembership } from "../_shared/whop.ts";
import { corsHeaders, isAllowedOrigin } from "../_shared/cors.ts";

export interface Merchant { id: string; verified: boolean; honor: boolean }
export interface Subscription {
  mode: string;
  status: string;
  whop_membership_id: string | null;
  cancel_at_period_end: boolean;
}
export interface Deps {
  getUserId(token: string): Promise<string | null>;
  getMerchant(userId: string): Promise<Merchant | null>;
  settings(): Promise<{ live: boolean; accountId: string | null }>;
  /** Identifiant du tarif Whop de la formule (null : pas encore renseigné). */
  whopPlanId(tier: string, period: string): Promise<string | null>;
  getSubscription(merchantId: string): Promise<Subscription | null>;
  saveSubscription(merchantId: string, patch: SubscriptionPatch): Promise<void>;
  /** Option du restaurateur (carte de fidélité), même forme que l'abonnement. */
  getAddon(merchantId: string, addon: string): Promise<Subscription | null>;
  saveAddon(merchantId: string, addon: string, patch: SubscriptionPatch): Promise<void>;
  /** Appel à l'API Whop (lève WhopError en cas d'échec). */
  whop<T>(method: "GET" | "POST" | "PATCH", path: string, body?: unknown): Promise<T>;
}

const TIERS = ["essentiel", "premium"];
const PERIODS = ["month", "year"];
/** Options payantes : formule Whop correspondante (tarifs de billing_plans). */
const ADDONS: Record<string, { tier: string; periods: string[] }> = { loyalty: { tier: "fidelite", periods: ["month"] } };
const ADDON_BY_TIER = Object.fromEntries(Object.entries(ADDONS).map(([addon, a]) => [a.tier, addon]));


/** Adresse de retour après paiement : une page du site uniquement (jamais un autre site). */
function returnUrl(raw: unknown): string | null {
  if (typeof raw !== "string" || raw.length > 300) return null;
  try {
    const u = new URL(raw);
    return isAllowedOrigin(u.origin) && !u.username && !u.password ? u.href : null;
  } catch {
    return null;
  }
}

export async function handle(req: Request, deps: Deps): Promise<Response> {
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

  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const userId = token ? await deps.getUserId(token) : null;
  if (!userId) return refuse(401, "unauthenticated", "Connectez-vous à votre compte restaurateur.");

  try {
    const merchant = await deps.getMerchant(userId);
    if (!merchant) return refuse(403, "not_merchant", "Réservé aux restaurateurs inscrits.");
    const sub = await deps.getSubscription(merchant.id);
    const whopSub = sub && sub.mode === "whop" && sub.whop_membership_id && sub.status !== "canceled" ? sub : null;

    if (body.action === "checkout") {
      const { plan, period } = body;
      const addon = typeof plan === "string" ? ADDON_BY_TIER[plan] : undefined;
      if (typeof plan !== "string" || typeof period !== "string"
          || !(addon ? ADDONS[addon].periods.includes(period) : TIERS.includes(plan) && PERIODS.includes(period))) {
        return refuse(400, "invalid", "Formule inconnue.");
      }
      const back = returnUrl(body.return_url);
      if (!back) return refuse(400, "invalid", "Adresse de retour refusée.");
      if (!merchant.verified || !merchant.honor) return refuse(403, "incomplete", "Terminez d'abord la vérification de votre établissement.");
      if (addon) {
        // Option : abonnement principal en cours, et pas déjà payée sur Whop
        if (!sub || sub.status === "canceled") return refuse(403, "no_subscription", "Choisissez d'abord votre abonnement FlashMiam.");
        const current = await deps.getAddon(merchant.id, addon);
        if (current && current.mode === "whop" && current.whop_membership_id && current.status !== "canceled") {
          return refuse(409, "already", "Cette option est déjà active.");
        }
      } else if (whopSub) return refuse(409, "already", "Vous avez déjà un abonnement en cours.");
      const settings = await deps.settings();
      if (!settings.live) return refuse(409, "demo", "Le paiement en ligne n'est pas encore ouvert.");
      const planId = await deps.whopPlanId(plan, period);
      if (!planId || !settings.accountId) return refuse(503, "unconfigured", "Cette formule n'est pas encore disponible. Réessayez plus tard.");
      const checkout = await deps.whop<{ purchase_url?: string }>("POST", "checkout_configurations", {
        account_id: settings.accountId,
        plan_id: planId,
        metadata: { merchant_id: merchant.id, plan, period },
        redirect_url: back,
      });
      const url = checkout.purchase_url;
      // Page de paiement Whop (adresse locale admise pour la copie de test)
      if (typeof url !== "string" || !/^(https:\/\/|http:\/\/localhost:\d+\/)[^\s"<>]+$/.test(url)) throw new WhopError(502, "Whop : lien de paiement absent");
      return json(200, { url });
    }

    if (body.action === "cancel" || body.action === "resume") {
      const addon = body.addon === undefined ? null : typeof body.addon === "string" && ADDONS[body.addon] ? body.addon : false;
      if (addon === false) return refuse(400, "invalid", "Option inconnue.");
      let target = whopSub;
      if (addon) {
        const a = await deps.getAddon(merchant.id, addon);
        target = a && a.mode === "whop" && a.whop_membership_id && a.status !== "canceled" ? a : null;
      }
      if (!target) return refuse(404, "none", addon ? "Aucune option payée à modifier." : "Aucun abonnement en cours à modifier.");
      const cancel = body.action === "cancel";
      // PATCH avec cancel_at_period_end : vrai = fin à l'échéance (accès conservé jusque-là), faux = résiliation annulée.
      // (L'action « cancel » de Whop sans ce paramètre couperait l'accès immédiatement : jamais utilisée ici.)
      const m = await deps.whop<WhopMembership>("PATCH", `memberships/${encodeURIComponent(target.whop_membership_id!)}`, { cancel_at_period_end: cancel });
      const patch = subscriptionPatch(m);
      if (!patch || patch.whop_membership_id !== target.whop_membership_id) throw new WhopError(502, "Whop : réponse inattendue");
      if (addon) await deps.saveAddon(merchant.id, addon, patch);
      else await deps.saveSubscription(merchant.id, patch);
      return json(200, { subscription: { status: patch.status, cancel_at_period_end: patch.cancel_at_period_end, current_period_end: patch.current_period_end } });
    }

    return refuse(400, "invalid", "Action inconnue.");
  } catch (e) {
    console.error("whop-billing :", e instanceof Error ? e.message : e);
    if (e instanceof WhopError) return refuse(502, "whop", "Le service de paiement ne répond pas. Réessayez dans un instant.");
    return refuse(500, "server", "Opération impossible pour le moment. Réessayez plus tard.");
  }
}
