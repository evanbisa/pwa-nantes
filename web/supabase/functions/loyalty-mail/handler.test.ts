// Tests de la fonction loyalty-mail, sans réseau : deno test supabase/functions/
import { assert, assertEquals } from "jsr:@std/assert@1";
import { compose, handle, progressText, type Deps, type Mail, type MailRow } from "./handler.ts";

const TOKEN = "0b6f1c3e-8a4d-4f2e-9c1a-2d3e4f5a6b7c";
const ROW: MailRow = {
  id: "11111111-2222-3333-4444-555555555555", kind: "near", email: "lea@exemple.fr", first_name: "Léa",
  merchant_id: "aaaaaaaa-0000-0000-0000-000000000005", merchant_name: "Chez <Sam>",
  card: { name: "Club Burger", unit: "visit", goal: 5, icon: "🍔", color: "tomato" },
  balance: 4, remaining: 1, reward: "Un menu offert", note: "À très vite !", unsubscribe: TOKEN,
  subject: "Plus que 1 tampon chez Chez <Sam>", body: "Bonjour Léa,\nEncore 1 tampon et c'est : Un menu offert. <b>Merci</b>",
};
function fakeDeps(over: Partial<Deps> = {}, rows: MailRow[] = [ROW]) {
  const calls = { sent: [] as Mail[], finished: [] as [string, boolean][], claimed: [] as boolean[], unsub: [] as string[], pushed: 0 };
  const deps: Deps = {
    checkToken: (t) => Promise.resolve(t === "jeton-cron"),
    claim: (_l, notifyOnly) => { calls.claimed.push(notifyOnly); return Promise.resolve(notifyOnly ? [] : rows); },
    finish: (id, ok) => { calls.finished.push([id, ok]); return Promise.resolve(); },
    unsubscribe: (t) => { calls.unsub.push(t); return Promise.resolve(true); },
    send: (m) => { calls.sent.push(m); return Promise.resolve(); },
    push: () => { calls.pushed++; return Promise.resolve(); },
    siteUrl: "https://flashmiam.fr", functionUrl: "https://x.supabase.co/functions/v1/loyalty-mail",
    ...over,
  };
  return { deps, calls };
}
const cron = (deps: Deps, token = "jeton-cron") =>
  handle(new Request("https://x.supabase.co/functions/v1/loyalty-mail", { method: "POST", headers: { "x-cron-token": token } }), deps);

Deno.test("relances : réservées à la tâche planifiée", async () => {
  const { deps, calls } = fakeDeps();
  assertEquals((await cron(deps, "faux")).status, 401);
  assertEquals((await handle(new Request("https://x/", { method: "POST" }), deps)).status, 401);
  assertEquals(calls.claimed.length, 0);
});
Deno.test("relances : e-mail envoyé, marqué envoyé, puis alertes push", async () => {
  const { deps, calls } = fakeDeps();
  const res = await cron(deps);
  assertEquals((await res.json()).sent, 1);
  assertEquals(calls.finished, [[ROW.id, true]]);
  assertEquals(calls.sent[0].subject, "Plus que 1 tampon chez Chez <Sam>");
  assertEquals(calls.pushed, 1);
});
Deno.test("relances : sans service d'e-mail, notifications seulement", async () => {
  const { deps, calls } = fakeDeps({ send: null });
  assertEquals((await (await cron(deps)).json()).emails, "non configuré");
  assertEquals(calls.claimed, [true]);
});
Deno.test("relances : échec d'envoi → réessayée plus tard (les autres partent)", async () => {
  let n = 0;
  const { deps, calls } = fakeDeps({ send: () => (++n === 1 ? Promise.reject(new Error("HTTP 500")) : Promise.resolve()) }, [ROW, { ...ROW, id: "x2" }]);
  const body = await (await cron(deps)).json();
  assertEquals([body.sent, body.failed], [1, 1]);
  assertEquals(calls.finished, [[ROW.id, false], ["x2", true]]);
});
Deno.test("e-mail : textes échappés, lien de la carte et désinscription en un clic", () => {
  const m = compose(ROW, "https://flashmiam.fr", "https://x.supabase.co/functions/v1/loyalty-mail");
  assert(!m.html.includes("<Sam>") && m.html.includes("Chez &lt;Sam&gt;"));
  assert(m.html.includes("https://flashmiam.fr/?r=aaaaaaaa-0000-0000-0000-000000000005&amp;t=loyalty"));
  assert(m.text.includes(`https://flashmiam.fr/?emails=stop&t=${TOKEN}`));
  assertEquals(m.headers["List-Unsubscribe"], `<https://x.supabase.co/functions/v1/loyalty-mail?unsubscribe=${TOKEN}>`);
  assertEquals(m.headers["List-Unsubscribe-Post"], "List-Unsubscribe=One-Click");
  assert(m.html.includes("🍔 🍔 🍔 🍔 ○"));
  // Texte rendu par la base : un paragraphe par ligne, échappé (le restaurateur ne peut pas glisser de HTML)
  assert(m.html.includes(">Bonjour Léa,</td>") && m.html.includes("Encore 1 tampon et c&#39;est : Un menu offert. &lt;b&gt;Merci&lt;/b&gt;"));
  assert(m.text.startsWith("Bonjour Léa,\n\nEncore 1 tampon"));
  assert(m.html.includes("background:#b5321c;color:#ffffff"));   // couleur « tomate » du site
});
Deno.test("e-mail : couleur libre et forme des tampons du restaurateur", () => {
  const card = { ...ROW.card, color: "custom", bg: "#F0E6D2", stamp: "heart" as const, shape: "square" as const };
  const m = compose({ ...ROW, card }, "https://f", "https://u");
  assert(m.html.includes("background:#f0e6d2;color:#16213a"));   // fond clair : texte foncé
  assertEquals(progressText({ ...ROW, card }), "♥ ♥ ♥ ♥ □");
  assertEquals(progressText({ ...ROW, card: { ...card, layout: "bar" } }), "4 / 5 tampons");
  assertEquals(progressText({ ...ROW, card: { ...ROW.card, unit: "point", goal: 200 }, balance: 160 }), "160 / 200 points");
  // Couleur libre illisible (refusée par la base) : la couleur par défaut
  assert(compose({ ...ROW, card: { ...ROW.card, color: "custom", bg: "#808080" } }, "https://f", "https://u").html.includes("background:#1d2235"));
});
Deno.test("e-mail : sans texte rendu par la base, un texte simple", () => {
  const m = compose({ ...ROW, subject: undefined, body: undefined, first_name: null }, "https://f", "https://u");
  assertEquals(m.subject, "Chez <Sam> : votre carte de fidélité");
  assert(m.text.startsWith("Bonjour,\n\nVotre carte « Club Burger » vous attend : Un menu offert."));
});
Deno.test("désinscription : POST en un clic, GET renvoyé vers le site, jeton invalide refusé", async () => {
  const { deps, calls } = fakeDeps();
  const post = await handle(new Request(`https://x/?unsubscribe=${TOKEN}`, { method: "POST", body: "List-Unsubscribe=One-Click" }), deps);
  assertEquals([post.status, (await post.json()).ok], [200, true]);
  assertEquals(calls.unsub, [TOKEN]);
  const get = await handle(new Request(`https://x/?unsubscribe=${TOKEN}`), deps);
  assertEquals([get.status, get.headers.get("Location")], [303, `https://flashmiam.fr/?emails=stop&t=${TOKEN}`]);
  assertEquals((await handle(new Request("https://x/?unsubscribe=<script>", { method: "POST" }), deps)).status, 400);
  assertEquals(calls.unsub.length, 1);
});
