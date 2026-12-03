-- =============================================================================
-- Messages programmés des restaurateurs et mises à jour des cartes du Wallet (projet en ligne uniquement : contient
-- son adresse). À lancer une fois, après la migration 20261204090000_messages_wallet.sql, dans l'éditeur SQL.
-- Toutes les 5 minutes :
--   1. la base envoie les messages programmés arrivés à l'heure (public.release_merchant_messages : notifications
--      créées dans l'appli ; un message en retard de plus de 3 heures est annulé) ;
--   2. la fonction « send-push » transmet ces notifications aux téléphones (alertes) ;
--   3. la fonction « wallet » met à jour les cartes de fidélité du Wallet qui ont changé (alerte aux iPhone,
--      mise à jour chez Google). Sans configuration Wallet, elle ne fait rien.
-- Les deux fonctions n'envoient que ce que la base a déjà décidé : elles ne demandent pas de jeton.
-- Relancer ce script remplace la tâche du même nom.
-- =============================================================================
create extension if not exists pg_cron with schema pg_catalog;
create extension if not exists pg_net with schema extensions;
select cron.schedule('flashmiam-messages-wallet', '*/5 * * * *', $job$
  select public.release_merchant_messages();
  select net.http_post(
    url := 'https://fnypgfyxbyaqrnklhjxc.supabase.co/functions/v1/send-push',
    headers := '{"Content-Type": "application/json"}'::jsonb,
    body := '{"action": "send"}'::jsonb,
    timeout_milliseconds := 60000
  );
  select net.http_post(
    url := 'https://fnypgfyxbyaqrnklhjxc.supabase.co/functions/v1/wallet',
    headers := '{"Content-Type": "application/json"}'::jsonb,
    body := '{"action": "sync"}'::jsonb,
    timeout_milliseconds := 60000
  );
$job$);
