-- =============================================================================
-- Relances des cartes de fidélité (projet en ligne uniquement : contient son adresse).
-- Toutes les 15 minutes, la base appelle la fonction serveur « loyalty-mail », qui envoie les relances arrivées
-- à échéance (e-mail si un service est configuré, sinon notification dans l'appli seulement).
-- Même jeton « x-cron-token » que le ménage quotidien (private.app_secrets, « purge_token ») : la fonction refuse
-- tout appel qui ne vient pas d'une tâche planifiée de la base. Relancer ce script remplace la tâche du même nom.
-- =============================================================================
create extension if not exists pg_cron with schema pg_catalog;
create extension if not exists pg_net with schema extensions;
select cron.schedule('flashmiam-loyalty-mail', '*/15 * * * *', $job$
  select net.http_post(
    url := 'https://fnypgfyxbyaqrnklhjxc.supabase.co/functions/v1/loyalty-mail',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-cron-token', (select s.value from private.app_secrets s where s.name = 'purge_token')
    ),
    body := '{}'::jsonb,
    timeout_milliseconds := 60000
  )
$job$);
