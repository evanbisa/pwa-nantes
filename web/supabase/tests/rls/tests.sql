-- Scénarios de sécurité : visiteur anonyme, étudiant, restaurateur propriétaire, autre restaurateur, serveur (service_role).
\set ON_ERROR_STOP on
\set QUIET on
create schema t; grant usage on schema t to public;
create table t.results (n serial, ok boolean, label text); grant all on t.results, t.results_n_seq to public;
create function t.ok(cond boolean, label text) returns void language plpgsql as $$
begin insert into t.results(ok, label) values (coalesce(cond, false), label); end $$;
-- exécute une requête qui DOIT échouer (avec le rôle courant)
create function t.fails(q text, label text) returns void language plpgsql as $$
begin
  begin execute q; exception when others then insert into t.results(ok, label) values (true, label || '  [' || sqlerrm || ']'); return; end;
  insert into t.results(ok, label) values (false, label || '  [aucune erreur]');
end $$;
-- nombre de lignes affectées (0 = bloqué silencieusement par RLS)
create function t.affected(q text) returns int language plpgsql as $$ declare n int; begin execute q; get diagnostics n = row_count; return n; end $$;
grant execute on all functions in schema t to public;

-- Comptes créés par Supabase Auth (mot de passe haché par Supabase)
insert into auth.users (id, email, encrypted_password, raw_user_meta_data) values
  ('11111111-1111-1111-1111-111111111111', 'karim@resto.fr', '$2a$10$hash', '{"role":"merchant","first_name":"Karim","last_name":"Benali","phone":"06 12 34 56 78"}'),
  ('22222222-2222-2222-2222-222222222222', 'nina@resto.fr',  '$2a$10$hash', '{"role":"merchant","first_name":"Nina"}'),
  ('33333333-3333-3333-3333-333333333333', 'lea@etu.fr',     '$2a$10$hash', '{"role":"admin","first_name":"Léa"}');
select t.ok((select role = 'merchant' and phone = '06 12 34 56 78' from profiles where id = '11111111-1111-1111-1111-111111111111'), 'inscription : profil restaurateur créé automatiquement');
select t.ok((select role = 'student' from profiles where id = '33333333-3333-3333-3333-333333333333'), 'inscription : rôle inconnu (« admin ») → étudiant');
-- Seule exception : l'adresse d'invitation d'un équipier (merchant_staff), lisible par son restaurateur seul (voir plus bas)
select t.ok(not exists (select 1 from information_schema.columns where table_schema = 'public' and column_name in ('email', 'password', 'encrypted_password')
  and (table_name, column_name) <> ('merchant_staff', 'email')), 'aucune table publique ne contient d''e-mail ni de mot de passe');
insert into auth.users (id, email, raw_user_meta_data) values ('44444444-4444-4444-4444-444444444444', 'camille@gmail.com', '{"full_name":"Camille Martin","role":"merchant_no"}');
select t.ok((select role = 'student' and first_name = 'Camille' from profiles where id = '44444444-4444-4444-4444-444444444444'), 'compte Google : profil étudiant, prénom repris de Google');
delete from auth.users where id = '44444444-4444-4444-4444-444444444444';

-- Le serveur crée les fiches après vérification du SIRET
set role service_role;
insert into merchants (id, user_id, name, category) values
  ('aaaaaaaa-0000-0000-0000-000000000001', '11111111-1111-1111-1111-111111111111', 'Le Bon Burger', 'burger'),
  ('aaaaaaaa-0000-0000-0000-000000000002', '22222222-2222-2222-2222-222222222222', 'Chez Nina', 'pizza');
insert into merchant_private (merchant_id, siret, siret_verified_at) values
  ('aaaaaaaa-0000-0000-0000-000000000001', '12345678900017', null),
  ('aaaaaaaa-0000-0000-0000-000000000002', '98765432100019', now());
select t.fails($$insert into merchants (user_id, name) values ('33333333-3333-3333-3333-333333333333', 'Faux resto')$$, 'un compte étudiant ne peut pas posséder de fiche');
reset role;

-- ===== Restaurateur propriétaire (Karim) =====
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role authenticated;
select t.fails($$insert into merchants (user_id, name) values ('11111111-1111-1111-1111-111111111111', 'Doublon')$$, 'restaurateur : création directe de fiche interdite (passe par le serveur)');
select t.ok((select count(*) = 1 and bool_and(name = 'Le Bon Burger') from my_merchant()), 'restaurateur : retrouve sa fiche en brouillon (my_merchant)');
select t.ok(t.affected($$update merchants set description = 'Burgers smashés maison, pain brioché du boulanger voisin.', address = '12 Place Napoléon 85000 La Roche-sur-Yon',
  lat = 46.6706, lng = -1.4268, photos_urls = '{https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/photos/aaaaaaaa-0000-0000-0000-000000000001/a.jpg}',
  opening_hours = '{"services":[["11:30","14:30"]],"closed_on":[1]}',
  menu_json = '[{"section":"Burgers","name":"Le Classique","price":9.5,"desc":"Cheddar"}]' where id = 'aaaaaaaa-0000-0000-0000-000000000001'$$) = 1, 'restaurateur : modifie le contenu de sa fiche');
select t.ok(t.affected($$update merchants set name = 'Piratage' where id = 'aaaaaaaa-0000-0000-0000-000000000002'$$) = 0, 'restaurateur : la fiche d''un autre est intouchable (0 ligne)');
select t.fails($$update merchants set user_id = '22222222-2222-2222-2222-222222222222' where id = 'aaaaaaaa-0000-0000-0000-000000000001'$$, 'restaurateur : ne peut pas changer le propriétaire');
select t.fails($$update merchants set published_at = now() where id = 'aaaaaaaa-0000-0000-0000-000000000001'$$, 'restaurateur : ne peut pas modifier la date de publication');
select t.fails($$update merchant_private set siret = '00000000000000'$$, 'restaurateur : ne peut pas modifier son SIRET');
select t.fails($$update merchant_private set siret_verified_at = now()$$, 'restaurateur : ne peut pas se déclarer « SIRET vérifié »');
select t.fails($$insert into merchant_private (merchant_id, siret) values ('aaaaaaaa-0000-0000-0000-000000000001', '11111111111111')$$, 'restaurateur : ne peut pas ajouter de SIRET lui-même');
select t.ok((select count(*) = 1 and bool_and(siret = '12345678900017') from merchant_private), 'restaurateur : voit SON SIRET, et seulement le sien');
select t.fails($$update merchants set status = 'published' where id = 'aaaaaaaa-0000-0000-0000-000000000001'$$, 'publication refusée tant que le SIRET n''est pas vérifié');
select t.fails($$update merchants set lat = 47.2184, lng = -1.5536 where id = 'aaaaaaaa-0000-0000-0000-000000000001'$$, 'adresse hors de La Roche-sur-Yon refusée (Nantes)');
select t.fails($$update merchants set menu_json = '[{"name":"X","price":-2}]' where id = 'aaaaaaaa-0000-0000-0000-000000000001'$$, 'carte invalide refusée (nom trop court, prix négatif)');
select t.fails($$update merchants set opening_hours = '{"services":[["25:00","14:00"]]}' where id = 'aaaaaaaa-0000-0000-0000-000000000001'$$, 'horaires invalides refusés');
select t.fails($$update merchants set photos_urls = array_fill('u'::text, array[11]) where id = 'aaaaaaaa-0000-0000-0000-000000000001'$$, '11 photos refusées (10 au maximum)');
select t.fails($$update profiles set role = 'student' where id = '11111111-1111-1111-1111-111111111111'$$, 'profil : le rôle ne peut pas être changé');
select t.ok(t.affected($$update profiles set phone = '06 00 00 00 00' where id = '11111111-1111-1111-1111-111111111111'$$) = 1, 'profil : modifie son téléphone');
select t.ok((select count(*) = 1 from profiles), 'profil : ne voit que le sien');
select t.fails($$select email from auth.users$$, 'connecté : la table des comptes (e-mails, mots de passe) est inaccessible');
reset role;

-- Le serveur valide le SIRET (vérification Sirene)
set role service_role;
update merchant_private set siret_verified_at = now() where merchant_id = 'aaaaaaaa-0000-0000-0000-000000000001';
reset role;

set role authenticated;
select t.fails($$update merchants set status = 'published' where id = 'aaaaaaaa-0000-0000-0000-000000000001'$$, 'publication refusée sans attestation sur l''honneur');
update merchants set honor_at = now() where id = 'aaaaaaaa-0000-0000-0000-000000000001';
select t.fails($$update merchants set status = 'published' where id = 'aaaaaaaa-0000-0000-0000-000000000001'$$, 'publication refusée sans abonnement');
select t.fails($$insert into merchant_subscriptions (merchant_id, mode) values ('aaaaaaaa-0000-0000-0000-000000000001', 'stripe')$$, 'abonnement « payé » impossible à déclarer soi-même');
select t.fails($$insert into merchant_subscriptions (merchant_id) values ('aaaaaaaa-0000-0000-0000-000000000002')$$, 'abonnement sur la fiche d''un autre refusé');
select t.ok(t.affected($$insert into merchant_subscriptions (merchant_id) values ('aaaaaaaa-0000-0000-0000-000000000001')$$) = 1, 'abonnement de démonstration souscrit');
select t.fails($$update merchants set is_test = true where id = 'aaaaaaaa-0000-0000-0000-000000000001'$$, 'restaurateur : ne peut pas modifier le marquage « fiche de test »');
-- Justificatifs facultatifs à l'inscription : sans eux, la fiche attend (« awaiting_docs ») et reste invisible
select t.ok(t.affected($$update merchants set status = 'published' where id = 'aaaaaaaa-0000-0000-0000-000000000001'$$) = 1, 'publication sans justificatifs acceptée (inscription faite avec le restaurateur)');
select t.ok((select status = 'awaiting_docs' and published_at is null from merchants where id = 'aaaaaaaa-0000-0000-0000-000000000001'), 'sans Kbis ni attestation d''hygiène : fiche en attente, pas en ligne');
select t.ok(not private.merchant_is_live('aaaaaaaa-0000-0000-0000-000000000001'), 'fiche en attente des justificatifs : invisible (avis, stories, offres)');
select t.ok(t.affected($$insert into storage.objects (bucket_id, name) values ('documents', 'aaaaaaaa-0000-0000-0000-000000000001/kbis--1--kbis.pdf')$$) = 1, 'Kbis déposé après l''inscription');
select t.ok(t.affected($$update merchants set status = 'published' where id = 'aaaaaaaa-0000-0000-0000-000000000001'$$) = 1
  and (select status = 'awaiting_docs' from merchants where id = 'aaaaaaaa-0000-0000-0000-000000000001'), 'Kbis seul : la fiche attend encore l''attestation d''hygiène');
select t.ok(t.affected($$insert into storage.objects (bucket_id, name) values ('documents', 'aaaaaaaa-0000-0000-0000-000000000001/hygiene--1--haccp.pdf')$$) = 1, 'attestation d''hygiène déposée');
select t.ok(t.affected($$update merchants set status = 'published' where id = 'aaaaaaaa-0000-0000-0000-000000000001'$$) = 1, 'publication acceptée : SIRET vérifié, attestation, abonnement, justificatifs et fiche complète');
-- Vérification par l'équipe (Kbis relu) avant la carte
select t.ok((select status = 'awaiting_review' and published_at is null from merchants where id = 'aaaaaaaa-0000-0000-0000-000000000001')
            and not private.merchant_is_live('aaaaaaaa-0000-0000-0000-000000000001'), 'justificatifs déposés : fiche en vérification par l''équipe, pas encore en ligne');
select t.fails($$update merchants set approved_at = now(), review_note = null where id = 'aaaaaaaa-0000-0000-0000-000000000001'$$, 'restaurateur : ne peut pas valider sa propre fiche');
select t.ok((select approved_at is null and status = 'awaiting_review' from merchants where id = 'aaaaaaaa-0000-0000-0000-000000000001'), 'restaurateur : fiche toujours en vérification');
select t.fails($$select public.team_review_merchant('aaaaaaaa-0000-0000-0000-000000000001', true)$$, 'restaurateur : validation par l''équipe refusée');
select t.fails($$select public.team_review_queue()$$, 'restaurateur : liste des fiches à vérifier refusée');
reset role;
insert into team_admins (user_id) values ('33333333-3333-3333-3333-333333333333');
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select t.ok((select jsonb_array_length(q) = 1 and q -> 0 ->> 'siret' = '12345678900017' and jsonb_array_length(q -> 0 -> 'documents') = 2
             from (select public.team_review_queue() q) x), 'équipe : fiche à vérifier listée avec SIRET et justificatifs');
select t.fails($$select public.team_review_merchant('aaaaaaaa-0000-0000-0000-000000000001', false, 'non')$$, 'équipe : refus sans motif (5 caractères) impossible');
select t.ok(public.team_review_merchant('aaaaaaaa-0000-0000-0000-000000000001', false, 'Kbis illisible, merci de le renvoyer') = 'draft', 'équipe : refus avec motif, la fiche repasse en brouillon');
reset role;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role authenticated;
select t.ok((select review_note = 'Kbis illisible, merci de le renvoyer' from merchants where id = 'aaaaaaaa-0000-0000-0000-000000000001'), 'restaurateur : voit le motif du refus');
select t.ok(t.affected($$update merchants set status = 'published' where id = 'aaaaaaaa-0000-0000-0000-000000000001'$$) = 1, 'restaurateur : remet sa fiche en ligne après correction');
select t.ok((select status = 'awaiting_review' from merchants where id = 'aaaaaaaa-0000-0000-0000-000000000001'), 'restaurateur : après correction, la fiche repart en vérification');
reset role;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select t.ok(public.team_review_merchant('aaaaaaaa-0000-0000-0000-000000000001', true) = 'published', 'équipe : fiche validée, mise en ligne');
select t.ok(jsonb_array_length(public.team_review_queue()) = 0, 'équipe : plus rien à vérifier');
reset role;
delete from team_admins where user_id = '33333333-3333-3333-3333-333333333333';
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role authenticated;
select t.ok((select status = 'published' and approved_at is not null and review_note is null from merchants where id = 'aaaaaaaa-0000-0000-0000-000000000001')
            and private.merchant_is_live('aaaaaaaa-0000-0000-0000-000000000001'), 'fiche validée : en ligne, motif effacé');
select t.ok((select published_at is not null from merchants where id = 'aaaaaaaa-0000-0000-0000-000000000001'), 'date de publication renseignée automatiquement');
select t.fails($$update merchants set photos_urls = '{}' where id = 'aaaaaaaa-0000-0000-0000-000000000001'$$, 'fiche publiée : impossible de retirer toutes les photos');
reset role;

-- ===== Étudiant connecté (Léa) =====
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select t.ok((select array_agg(name) = '{Le Bon Burger}' from merchants), 'étudiant : voit uniquement les commerces publiés (pas le brouillon de Nina)');
select t.ok((select menu_json -> 0 ->> 'name' = 'Le Classique' from merchants), 'étudiant : lit le menu du commerce');
select t.ok((select count(*) = 0 from merchant_private), 'étudiant : aucun SIRET visible');
select t.ok((select count(*) = 1 from profiles), 'étudiant : ne voit que son propre profil');
select t.ok((select count(*) = 0 from my_merchant()), 'étudiant : my_merchant() ne renvoie rien');
select t.ok(t.affected($$update merchants set name = 'Tag'$$) = 0, 'étudiant : aucune fiche modifiable');
reset role;

-- ===== Visiteur anonyme (inspecteur web, clé publique) =====
select set_config('request.jwt.claims', '', false);
set role anon;
select t.ok((select count(*) = 1 from merchants), 'anonyme : voit les commerces publiés (nom, menu, statut)');
select t.fails($$select siret from merchant_private$$, 'anonyme : SIRET inaccessible');
select t.fails($$select * from profiles$$, 'anonyme : profils inaccessibles');
select t.fails($$select email, encrypted_password from auth.users$$, 'anonyme : e-mails et mots de passe inaccessibles');
select t.fails($$select * from my_merchant()$$, 'anonyme : my_merchant() refusé');
select t.fails($$update merchants set name = 'Tag'$$, 'anonyme : aucune écriture possible');
select t.fails($$delete from merchants$$, 'anonyme : aucune suppression possible');
reset role;

-- ===== Abonnements et statistiques =====
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select t.ok(t.affected($$insert into follows (merchant_id) values ('aaaaaaaa-0000-0000-0000-000000000001')$$) = 1, 'étudiante : s''abonne à un commerce en ligne');
select t.fails($$insert into follows (merchant_id) values ('aaaaaaaa-0000-0000-0000-000000000001')$$, 'abonnement en double refusé');
select t.fails($$insert into follows (merchant_id) values ('aaaaaaaa-0000-0000-0000-000000000002')$$, 'abonnement à une fiche non publiée refusé');
select t.fails($$insert into follows (user_id, merchant_id) values ('22222222-2222-2222-2222-222222222222', 'aaaaaaaa-0000-0000-0000-000000000001')$$, 'impossible d''abonner quelqu''un d''autre');
select t.ok((select count(*) = 1 from follows), 'étudiante : voit son abonnement');
select track_visit('aaaaaaaa-0000-0000-0000-000000000001', 'view');
select track_visit('aaaaaaaa-0000-0000-0000-000000000001', 'view');
select track_visit('aaaaaaaa-0000-0000-0000-000000000001', 'walk');
select track_visit('aaaaaaaa-0000-0000-0000-000000000001', 'car');
select track_visit('aaaaaaaa-0000-0000-0000-000000000001', 'menu');
select t.fails($$select track_merchant_event('aaaaaaaa-0000-0000-0000-000000000001', 'view')$$, 'étudiante : l''ancien compteur direct n''est plus appelable (seul track_visit compte)');
select t.ok((select count(*) = 0 from merchant_stats), 'étudiante : ne voit aucune statistique');
select t.ok((select count(*) = 0 from my_merchant_stats(7)), 'étudiante : my_merchant_stats ne renvoie rien');
select t.fails($$select * from merchant_visitors$$, 'étudiante : liste des visiteurs inaccessible');
reset role;
select set_config('request.jwt.claims', '', false);
set role anon;
select t.fails($$select track_visit('aaaaaaaa-0000-0000-0000-000000000001', 'view')$$, 'visiteur sans compte : ne peut pas faire compter de visite');
select t.fails($$select track_merchant_event('aaaaaaaa-0000-0000-0000-000000000001', 'view')$$, 'visiteur sans compte : compteur direct inappelable');
select t.ok((select merchant_follower_count('aaaaaaaa-0000-0000-0000-000000000001') = 1), 'anonyme : nombre d''abonnés visible (1)');
select t.fails($$select * from follows$$, 'anonyme : liste des abonnés inaccessible');
select t.fails($$select track_visit('aaaaaaaa-0000-0000-0000-000000000001', 'hack')$$, 'visiteur sans compte : évènement inconnu refusé');
select t.fails($$update merchant_stats set views = 9999$$, 'anonyme : compteurs non modifiables');
select t.fails($$select * from my_merchant_stats(7)$$, 'anonyme : tableau de bord inaccessible');
select t.fails($$select * from private.my_merchant_stats(7)$$, 'anonyme : fonction privée du tableau de bord inappelable');
select t.fails($$select private.can_follow('aaaaaaaa-0000-0000-0000-000000000001')$$, 'anonyme : fonction privée d''abonnement inappelable');
reset role;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role authenticated;
select track_visit('aaaaaaaa-0000-0000-0000-000000000001', 'view');   -- le propriétaire : non compté
select t.fails($$insert into follows (merchant_id) values ('aaaaaaaa-0000-0000-0000-000000000001')$$, 'restaurateur : ne peut pas suivre sa propre fiche');
select t.ok((select count(*) = 0 from follows), 'restaurateur : ne voit PAS qui le suit');
select t.fails($$select * from merchant_visitors$$, 'restaurateur : ne voit PAS qui l''a consulté');
select t.ok((select views = 2 and visitors = 1 and walk_clicks = 1 and car_clicks = 1 and menu_views = 1 and new_followers = 1
  from my_merchant_stats(7) order by day desc limit 1), 'restaurateur : 2 vues (la sienne et celle sans compte non comptées), 1 personne, 1 à pied, 1 en voiture, 1 menu, 1 nouvel abonné');
select t.ok((select count(*) = 7 from my_merchant_stats(7)) and (select count(*) = 30 from my_merchant_stats(30)) and (select count(*) = 90 from my_merchant_stats(500)), 'tableau de bord : 7, 30 jours, plafonné à 90');
select t.ok((select followers = 1 and visitors = 1 from my_merchant_totals(7)), 'totaux : 1 abonné, 1 personne');
reset role;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select t.ok(t.affected($$delete from follows where merchant_id = 'aaaaaaaa-0000-0000-0000-000000000001'$$) = 1, 'étudiante : se désabonne');
select t.ok(merchant_follower_count('aaaaaaaa-0000-0000-0000-000000000001') = 0, 'après désabonnement : 0 abonné');
insert into follows (merchant_id) values ('aaaaaaaa-0000-0000-0000-000000000001');
reset role;

-- ===== Photos des fiches et justificatifs =====
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role authenticated;
select t.ok(t.affected($$insert into storage.objects (bucket_id, name) values ('photos', 'aaaaaaaa-0000-0000-0000-000000000001/burger.jpg')$$) = 1, 'photo déposée dans le dossier de sa fiche');
select t.fails($$insert into storage.objects (bucket_id, name) values ('photos', 'aaaaaaaa-0000-0000-0000-000000000002/pirate.jpg')$$, 'photo dans le dossier d''une autre fiche refusée');
select t.ok(t.affected($$insert into storage.objects (bucket_id, name) values ('documents', 'aaaaaaaa-0000-0000-0000-000000000001/kbis.pdf')$$) = 1, 'justificatif déposé (stockage privé)');
select t.ok((select count(*) = 3 from storage.objects where bucket_id = 'documents'), 'restaurateur : voit ses justificatifs');
select t.ok(t.affected($$insert into storage.objects (bucket_id, name) values ('photos', 'aaaaaaaa-0000-0000-0000-000000000001/retiree.jpg')$$) = 1
  and t.affected($$delete from storage.objects where bucket_id = 'photos' and name = 'aaaaaaaa-0000-0000-0000-000000000001/retiree.jpg'$$) = 1, 'restaurateur : supprime une photo retirée de sa fiche');
reset role;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select t.ok((select count(*) = 0 from storage.objects where bucket_id = 'documents'), 'étudiante : ne voit AUCUN justificatif');
select t.ok(t.affected($$delete from storage.objects where bucket_id in ('photos', 'documents')$$) = 0, 'étudiante : ne peut supprimer ni photo ni justificatif');
reset role;
set role anon;
select t.ok((select count(*) = 0 from storage.objects where bucket_id = 'documents'), 'visiteur : aucun justificatif lisible');
reset role;
select t.ok((select not public from storage.buckets where id = 'documents') and (select public from storage.buckets where id = 'photos'), 'stockage : photos publiques, justificatifs privés');

-- ===== Stories et promotions =====
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role authenticated;
select t.ok(t.affected($$insert into promotions (merchant_id, kind, title, details) values ('aaaaaaaa-0000-0000-0000-000000000001', 'student', 'Menu étudiant à 8,90 €', 'Sur présentation de la carte')$$) = 1, 'restaurateur : publie une offre étudiante');
select t.ok(t.affected($$insert into promotions (merchant_id, kind, title) values ('aaaaaaaa-0000-0000-0000-000000000001', 'day', '2e burger à -50 %')$$) = 1, 'restaurateur : publie une promo du jour');
select t.ok((select ends_at <= now() + interval '24 hours' and ends_at > now() from promotions where kind = 'day'), 'promo du jour sans date choisie : fin ce soir à minuit');
insert into promotions (merchant_id, kind, title, ends_at, valid_days, valid_from, valid_to) values ('aaaaaaaa-0000-0000-0000-000000000001', 'lunch', 'Formule du mardi', now() + interval '10 days 3 hours', '{2}', '12:00', '14:00');
select t.ok((select ends_at > now() + interval '10 days' and valid_days = '{2}' and valid_from = '12:00' and valid_to = '14:00' from promotions where title = 'Formule du mardi'), 'offre : date et heure de fin choisies, valable le mardi de 12 h à 14 h');
select t.fails($$insert into promotions (merchant_id, kind, title, valid_from, valid_to) values ('aaaaaaaa-0000-0000-0000-000000000001', 'other', 'Créneau inversé', '14:00', '12:00')$$, 'offre : créneau horaire inversé refusé');
select t.fails($$insert into promotions (merchant_id, kind, title, valid_days) values ('aaaaaaaa-0000-0000-0000-000000000001', 'other', 'Jour 9', '{9}')$$, 'offre : jour de la semaine inconnu refusé');
select t.fails($$insert into promotions (merchant_id, kind, title, ends_at) values ('aaaaaaaa-0000-0000-0000-000000000001', 'other', 'Déjà finie', now() - interval '1 hour')$$, 'offre : date de fin passée refusée');
reset role;
delete from notifications where ref_id in (select id from promotions where title = 'Formule du mardi');
delete from promotions where title = 'Formule du mardi';
set role authenticated;
insert into promotions (merchant_id, kind, title) values ('aaaaaaaa-0000-0000-0000-000000000001', 'week', 'Formule semaine');
select t.ok((select extract(isodow from (ends_at - interval '1 second') at time zone 'Europe/Paris') = 7 from promotions where kind = 'week'), 'promo de la semaine : jusqu''à dimanche soir');
select t.fails($$insert into promotions (merchant_id, kind, title) values ('aaaaaaaa-0000-0000-0000-000000000002', 'other', 'Pirate')$$, 'restaurateur : promotion sur la fiche d''un autre refusée');
select t.fails($$insert into promotions (merchant_id, kind, title) values ('aaaaaaaa-0000-0000-0000-000000000001', 'other', 'x')$$, 'promotion : titre trop court refusé');
select t.fails($$insert into promotions (merchant_id, kind, title, photo_path) values ('aaaaaaaa-0000-0000-0000-000000000001', 'other', 'Photo volée', 'aaaaaaaa-0000-0000-0000-000000000002/promo-abcdef.jpg')$$, 'promotion : photo prise dans le dossier d''une autre fiche refusée');
select t.fails($$insert into promotions (merchant_id, kind, title, photo_path) values ('aaaaaaaa-0000-0000-0000-000000000001', 'other', 'Photo externe', 'https://pirate.example/x.jpg')$$, 'promotion : photo hors du stockage refusée');
select t.fails($$insert into promotions (merchant_id, kind, title, created_at) values ('aaaaaaaa-0000-0000-0000-000000000001', 'other', 'Antidatée', now() - interval '1 year')$$, 'promotion : date de création non modifiable');
insert into promotions (merchant_id, kind, title) select 'aaaaaaaa-0000-0000-0000-000000000001', 'other', 'Bon plan ' || g from generate_series(1, 3) g;
select t.fails($$insert into promotions (merchant_id, kind, title) values ('aaaaaaaa-0000-0000-0000-000000000001', 'other', 'Septième')$$, '7e promotion en cours refusée (6 au maximum)');
delete from promotions where title like 'Bon plan %';
-- Nouveaux types (19 novembre 2026) : week-end retiré le dimanche soir ; formule midi et afterwork sans fin imposée
select t.ok(t.affected($$insert into promotions (merchant_id, kind, title) values ('aaaaaaaa-0000-0000-0000-000000000001', 'weekend', 'Brunch du dimanche')$$) = 1, 'restaurateur : publie une promo du week-end');
select t.ok((select extract(isodow from (ends_at - interval '1 second') at time zone 'Europe/Paris') = 7 from promotions where kind = 'weekend'), 'promo du week-end : jusqu''à dimanche soir');
select t.ok(t.affected($$insert into promotions (merchant_id, kind, title) values ('aaaaaaaa-0000-0000-0000-000000000001', 'lunch', 'Formule midi à 11 €')$$) = 1
  and t.affected($$insert into promotions (merchant_id, kind, title) values ('aaaaaaaa-0000-0000-0000-000000000001', 'afterwork', 'Happy hour 18 h - 20 h')$$) = 1, 'restaurateur : publie une formule midi et un afterwork');
select t.ok((select count(*) = 2 from promotions where kind in ('lunch', 'afterwork') and ends_at is null), 'formule midi et afterwork : sans fin imposée');
reset role;
set role service_role;
delete from notifications where ref_id in (select id from promotions where kind in ('weekend', 'lunch', 'afterwork'));   -- (sans effet sur la suite)
delete from promotions where kind in ('weekend', 'lunch', 'afterwork');
reset role;
set role authenticated;
select t.ok(t.affected($$update merchants set accepts_meal_vouchers = true where id = 'aaaaaaaa-0000-0000-0000-000000000001'$$) = 1, 'restaurateur : indique qu''il accepte les titres-restaurant');
select t.ok(t.affected($$update merchants set accepts_meal_vouchers = true where id = 'aaaaaaaa-0000-0000-0000-000000000002'$$) = 0, 'titres-restaurant : la fiche d''un autre est intouchable');
select t.ok(t.affected($$insert into stories (merchant_id, background, caption) values ('aaaaaaaa-0000-0000-0000-000000000001', 'ocean', 'Nouveau burger au chèvre ce soir !')$$) = 1, 'restaurateur : publie une story texte');
select t.ok(t.affected($$insert into stories (merchant_id, image_path, caption) values ('aaaaaaaa-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000001/salle.jpg', 'Notre salle')$$) = 1, 'restaurateur : publie une story photo (dans le dossier de sa fiche)');
select t.ok((select bool_and(expires_at = created_at + interval '24 hours') from stories), 'story : 24 h par défaut');
insert into stories (merchant_id, background, caption, expires_at) values ('aaaaaaaa-0000-0000-0000-000000000001', 'ocean', 'Toute la semaine', now() + interval '72 hours');
select t.ok((select expires_at = created_at + interval '72 hours' from stories where caption = 'Toute la semaine'), 'story : durée choisie (72 h)');
insert into stories (merchant_id, background, caption, expires_at) values ('aaaaaaaa-0000-0000-0000-000000000001', 'ocean', 'Éternelle', now() + interval '1 year');
select t.ok((select expires_at = created_at + interval '7 days' from stories where caption = 'Éternelle'), 'story : durée ramenée à 1 semaine au maximum');
insert into stories (merchant_id, background, caption, expires_at) values ('aaaaaaaa-0000-0000-0000-000000000001', 'ocean', 'Déjà finie', now() - interval '1 day');
select t.ok((select expires_at = created_at + interval '1 hour' from stories where caption = 'Déjà finie'), 'story : fin dans le passé ramenée à 1 heure');
delete from stories where caption in ('Toute la semaine', 'Éternelle', 'Déjà finie');
select t.fails($$insert into stories (merchant_id, image_path) values ('aaaaaaaa-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000002/vol.jpg')$$, 'story : photo prise dans le dossier d''un autre refusée');
select t.fails($$insert into stories (merchant_id, image_path) values ('aaaaaaaa-0000-0000-0000-000000000001', '../../etc/passwd')$$, 'story : chemin de fichier invalide refusé');
select t.fails($$insert into stories (merchant_id, background) values ('aaaaaaaa-0000-0000-0000-000000000001', 'ocean')$$, 'story texte sans message refusée');
select t.fails($$insert into stories (merchant_id, background, caption) values ('aaaaaaaa-0000-0000-0000-000000000002', 'ocean', 'Story pirate')$$, 'story sur la fiche d''un autre refusée');
select t.fails($$update stories set expires_at = now() + interval '10 days'$$, 'story : prolongation interdite');
select t.ok(t.affected($$insert into storage.objects (bucket_id, name) values ('stories', 'aaaaaaaa-0000-0000-0000-000000000001/salle.jpg')$$) = 1, 'stockage : dépôt dans le dossier de sa fiche');
select t.fails($$insert into storage.objects (bucket_id, name) values ('stories', 'aaaaaaaa-0000-0000-0000-000000000002/vol.jpg')$$, 'stockage : dépôt dans le dossier d''un autre refusé');
select t.ok(t.affected($$insert into storage.objects (bucket_id, name) values ('stories', 'aaaaaaaa-0000-0000-0000-000000000001/expiree.jpg')$$) = 1
  and t.affected($$delete from storage.objects where bucket_id = 'stories' and name = 'aaaaaaaa-0000-0000-0000-000000000001/expiree.jpg'$$) = 1, 'stockage : le restaurateur supprime l''image d''une story');
reset role;
select t.ok((select count(*) = 1 from storage.buckets where id = 'stories' and public and file_size_limit = 5242880), 'stockage « stories » créé (public, 5 Mo, images)');
-- Une story expirée (insérée par le serveur pour le test)
set role service_role;
insert into stories (merchant_id, background, caption, created_at, expires_at) values ('aaaaaaaa-0000-0000-0000-000000000001', 'night', 'Story d''hier', now() - interval '30 hours', now() - interval '6 hours');
insert into promotions (merchant_id, kind, title, created_at, ends_at) values ('aaaaaaaa-0000-0000-0000-000000000001', 'other', 'Offre terminée', now() - interval '10 days', now() - interval '1 day');
reset role;
select set_config('request.jwt.claims', '', false);
set role anon;
select t.ok((select count(*) = 2 from stories), 'visiteur sans compte : voit les 2 stories en cours, sans abonnement');
select t.fails($$select 1 from promotions$$, 'visiteur sans compte : lecture directe des offres refusée (verrou côté serveur)');
select t.ok((select count(*) = 3 from guest_promotions()), 'visiteur sans compte : les 3 offres en cours comptées (guest_promotions)');
select t.ok((select count(*) = 3 from guest_promotions() where not locked and title is not null), 'visiteur sans compte : 3 offres ouvertes au plus, avec leur texte (ici les 3 du même restaurant)');
select t.ok(not exists (select 1 from stories where caption = 'Story d''hier') and not exists (select 1 from guest_promotions() where title = 'Offre terminée'), 'story expirée et promotion terminée : invisibles');
-- Plus de 3 offres : seules 3 gardent leur texte ; les autres arrivent sans titre ni détail
reset role;
set role service_role;
insert into promotions (merchant_id, kind, title, details) values ('aaaaaaaa-0000-0000-0000-000000000001', 'other', 'Offre cachée A', 'Détail caché'), ('aaaaaaaa-0000-0000-0000-000000000001', 'other', 'Offre cachée B', null);
reset role;
set role anon;
select t.ok((select count(*) = 5 from guest_promotions()) and (select count(*) = 3 from guest_promotions() where not locked)
  and (select count(*) = 2 from guest_promotions() where locked and title is null and details is null), 'visiteur sans compte : 5 offres en cours, texte de 3 seulement, les 2 autres verrouillées sans titre ni détail');
select t.ok(not exists (select 1 from guest_promotions() where locked and photo_path is not null), 'visiteur sans compte : aucune photo pour les offres verrouillées');
reset role;
set role service_role;
delete from notifications where ref_id in (select id from promotions where title like 'Offre cachée %');   -- (abonnés prévenus : sans effet sur la suite)
delete from promotions where title like 'Offre cachée %';
reset role;
set role anon;
select t.fails($$insert into stories (merchant_id, background, caption) values ('aaaaaaaa-0000-0000-0000-000000000001', 'ocean', 'Anonyme')$$, 'visiteur : ne peut pas publier de story');
select t.fails($$delete from promotions$$, 'visiteur : ne peut pas supprimer de promotion');
select t.fails($$select track_visit('aaaaaaaa-0000-0000-0000-000000000001', 'story')$$, 'visiteur sans compte : vue de story non comptée');
reset role;
select t.ok((select count(*) = 4 from promotions), 'aucune promotion supprimée (3 en cours + 1 terminée)');
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select track_visit('aaaaaaaa-0000-0000-0000-000000000001', 'story');
select t.ok(t.affected($$delete from stories$$) = 0, 'étudiante : ne peut pas supprimer les stories d''un restaurant');
select t.fails($$insert into promotions (merchant_id, kind, title) values ('aaaaaaaa-0000-0000-0000-000000000001', 'other', 'Fausse promo')$$, 'étudiante : ne peut pas publier de promotion');
reset role;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role authenticated;
select track_visit('aaaaaaaa-0000-0000-0000-000000000001', 'story');   -- le propriétaire : non compté
select t.ok((select story_views = 1 from merchant_stats order by day desc limit 1), 'statistiques : 1 affichage de story (ni le restaurateur ni le visiteur sans compte)');
select t.ok((select count(*) = 3 from stories), 'restaurateur : voit toutes ses stories, y compris l''expirée');
select t.ok(t.affected($$delete from stories where caption = 'Story d''hier'$$) = 1 and t.affected($$delete from promotions where title = 'Formule semaine'$$) = 1, 'restaurateur : supprime une story et une promotion');
reset role;

-- ===== Notifications (promos et stories des restaurants suivis) =====
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select t.ok((select count(*) filter (where kind = 'promo') = 6 and count(*) filter (where kind = 'story') = 1 from notifications),
  'abonnée : 6 notifications de promos et 1 seule de story (regroupées sur 6 h) ; rien pour l''offre terminée ni la story expirée');
select t.ok((select bool_and(title = 'Le Bon Burger' and merchant_id = 'aaaaaaaa-0000-0000-0000-000000000001') from notifications)
  and exists (select 1 from notifications where body = 'Offre étudiante : Menu étudiant à 8,90 €')
  and exists (select 1 from notifications where body = 'A publié une story : Nouveau burger au chèvre ce soir !'), 'notification : nom du restaurant et texte de l''offre ou de la story');
select t.fails($$insert into notifications (user_id, kind, title) values ('33333333-3333-3333-3333-333333333333', 'promo', 'Fausse')$$, 'impossible de créer soi-même une notification');
select t.ok(t.affected($$update notifications set read_at = now() where read_at is null$$) = 7, 'marque toutes ses notifications comme lues');
select t.fails($$update notifications set title = 'Modifié'$$, 'texte d''une notification non modifiable');
select t.fails($$update notifications set user_id = '22222222-2222-2222-2222-222222222222'$$, 'notification : destinataire non modifiable');
select t.ok(t.affected($$update profiles set notify_promos = false where id = '33333333-3333-3333-3333-333333333333'$$) = 1, 'préférences : désactive les notifications de promos');
reset role;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role authenticated;
select t.ok((select count(*) = 0 from notifications), 'restaurateur : ne voit pas les notifications de ses abonnés');
insert into promotions (merchant_id, kind, title) values ('aaaaaaaa-0000-0000-0000-000000000001', 'other', 'Frites offertes');
reset role;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select t.ok((select count(*) = 7 from notifications), 'promos désactivées : aucune nouvelle notification');
update profiles set notify_promos = true where id = '33333333-3333-3333-3333-333333333333';
reset role;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role authenticated; insert into promotions (merchant_id, kind, title) values ('aaaaaaaa-0000-0000-0000-000000000001', 'other', 'Dessert offert'); reset role;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select t.ok((select count(*) = 1 from notifications where read_at is null and body = 'Bon plan : Dessert offert'), 'promos réactivées : nouvelle notification non lue');
select t.ok(t.affected($$delete from notifications where body = 'Bon plan : Dessert offert'$$) = 1, 'efface une de ses notifications');
reset role;
-- Rafale publier / retirer : 8 promotions de suite
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role authenticated;
do $$ begin for i in 1..8 loop
  insert into public.promotions (merchant_id, kind, title) values ('aaaaaaaa-0000-0000-0000-000000000001', 'other', 'Rafale ' || i);
  delete from public.promotions where title = 'Rafale ' || i;
end loop; end $$;
reset role;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select t.ok((select count(*) = 10 from notifications where kind = 'promo'), 'anti-rafale : 10 notifications de promos au plus par restaurant et par jour');
reset role;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
set role authenticated;
select t.ok((select count(*) = 0 from notifications) and t.affected($$update notifications set read_at = null$$) = 0 and t.affected($$delete from notifications$$) = 0,
  'autre compte : ne voit, ne modifie ni n''efface les notifications d''autrui');
reset role;
select set_config('request.jwt.claims', '', false);
set role anon;
select t.fails($$select * from notifications$$, 'visiteur : aucun accès aux notifications');
reset role;

-- ===== Avis =====
insert into auth.users (id, email, raw_user_meta_data) values ('55555555-5555-5555-5555-555555555555', 'hugo@etu.fr', '{"first_name":"Hugo","last_name":"petit"}');
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select t.ok(t.affected($$insert into reviews (merchant_id, rating, comment) values ('aaaaaaaa-0000-0000-0000-000000000001', 5, '  Super burger, frites maison !  ')$$) = 1, 'client : donne son avis (5 étoiles)');
select t.ok((select author_name = 'Léa' and comment = 'Super burger, frites maison !' and reply is null from reviews where author_name = 'Léa'), 'avis : nom affiché tiré du profil (jamais l''e-mail), commentaire nettoyé');
select t.fails($$insert into reviews (merchant_id, rating) values ('aaaaaaaa-0000-0000-0000-000000000001', 3)$$, 'un seul avis par client et par restaurant');
select t.fails($$insert into reviews (merchant_id, rating) values ('aaaaaaaa-0000-0000-0000-000000000002', 4)$$, 'avis sur une fiche non publiée refusé');
select t.fails($$insert into reviews (merchant_id, user_id, rating) values ('aaaaaaaa-0000-0000-0000-000000000001', '55555555-5555-5555-5555-555555555555', 1)$$, 'avis au nom d''un autre refusé');
select t.fails($$update reviews set reply = 'Je me réponds' where author_name = 'Léa'$$, 'l''auteur ne peut pas écrire la réponse du restaurateur');
select t.fails($$update reviews set author_name = 'Le patron'$$, 'nom affiché non modifiable');
reset role;
select set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555","role":"authenticated"}', false);
set role authenticated;
select t.fails($$insert into reviews (merchant_id, rating) values ('aaaaaaaa-0000-0000-0000-000000000001', 6)$$, 'note hors de 1 à 5 refusée');
select t.fails($$insert into reviews (merchant_id, rating, comment) values ('aaaaaaaa-0000-0000-0000-000000000001', 4, repeat('a', 601))$$, 'commentaire de plus de 600 caractères refusé');
select t.ok(t.affected($$insert into reviews (merchant_id, rating) values ('aaaaaaaa-0000-0000-0000-000000000001', 3)$$) = 1, 'client : avis sans commentaire');
select t.ok((select author_name = 'Hugo P.' and comment is null from reviews where author_name = 'Hugo P.'), 'avis : nom affiché « Hugo P. » (initiale du nom)');
select t.ok(t.affected($$update reviews set rating = 4 where author_name = 'Léa'$$) = 0
  and t.affected($$delete from reviews where author_name = 'Léa'$$) = 0, 'client : ne modifie ni ne supprime l''avis d''un autre');
select t.ok(t.affected($$update reviews set rating = 5, comment = 'Encore meilleur la 2e fois' where author_name = 'Hugo P.'$$) = 1, 'client : modifie son avis');
reset role;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role authenticated;
select t.fails($$insert into reviews (merchant_id, rating) values ('aaaaaaaa-0000-0000-0000-000000000001', 5)$$, 'restaurateur : ne peut pas noter sa propre fiche');
select t.ok((select count(*) = 2 from notifications where kind = 'review') and exists (select 1 from notifications where body = '★★★★★ Léa : Super burger, frites maison !'),
  'restaurateur : notifié de chaque nouvel avis (note et extrait)');
select t.ok(t.affected($$update reviews set reply = 'Merci Léa, à très vite !' where author_name = 'Léa'$$) = 1, 'restaurateur : répond à un avis');
select t.ok((select replied_at is not null from reviews where author_name = 'Léa'), 'réponse : datée par la base');
select t.fails($$update reviews set rating = 1 where author_name = 'Léa'$$, 'restaurateur : ne peut pas modifier la note d''un client');
select t.ok(t.affected($$delete from reviews where author_name = 'Hugo P.'$$) = 0, 'restaurateur : ne peut pas supprimer un avis (0 ligne)');
select t.ok(t.affected($$update reviews set reported_at = '2000-01-01' where author_name = 'Hugo P.'$$) = 1, 'restaurateur : signale un avis');
select t.ok((select reported_at > now() - interval '1 minute' from reviews where author_name = 'Hugo P.'), 'signalement : daté par la base (date fournie ignorée)');
reset role;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select t.ok(exists (select 1 from notifications where kind = 'reply' and title = 'Le Bon Burger a répondu à votre avis' and body = 'Merci Léa, à très vite !'), 'client : notifié de la réponse du restaurateur');
reset role;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
set role authenticated;
select t.ok(t.affected($$update reviews set reply = 'Concurrence'$$) = 0, 'autre restaurateur : ne peut pas répondre aux avis d''une autre fiche');
select t.fails($$select user_id from reviews$$, 'connecté : l''identifiant des auteurs d''avis est illisible (avis d''une même personne non reliables)');
select t.fails($$select * from reviews where user_id = '33333333-3333-3333-3333-333333333333'$$, 'connecté : impossible de chercher les avis d''un compte donné');
select t.ok((select count(*) = 0 from my_reviews()), 'restaurateur sans avis : my_reviews vide');
reset role;
select set_config('request.jwt.claims', '', false);
set role anon;
select t.ok((select count(*) = 2 from reviews) and (select average = 5.0 and total = 2 from merchant_ratings() where merchant_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 'visiteur : lit les avis et la note moyenne (5,0 sur 2 avis)');
select t.fails($$insert into reviews (merchant_id, rating) values ('aaaaaaaa-0000-0000-0000-000000000001', 1)$$, 'visiteur : ne peut pas donner d''avis');
select t.fails($$select user_id from reviews$$, 'visiteur : l''identifiant du compte des auteurs d''avis est illisible');
select t.fails($$select * from my_reviews()$$, 'visiteur : my_reviews inappelable');
select t.ok((select count(*) = 2 and bool_and(author_name is not null) from (select id, rating, author_name, reply from reviews) x), 'visiteur : lit les avis (note, nom affiché, réponse)');
reset role;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select t.ok((select count(*) = 1 from my_reviews()) and (select merchant_id = 'aaaaaaaa-0000-0000-0000-000000000001' from my_reviews()), 'client : retrouve son avis (my_reviews), et seulement le sien');
select t.ok(t.affected($$delete from reviews where id = (select id from my_reviews())$$) = 1, 'client : supprime son avis');
select t.ok((select total = 1 from merchant_ratings() where merchant_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 'note moyenne recalculée après suppression (1 avis)');
reset role;

-- ===== Alertes push =====
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select register_push_subscription('https://fcm.googleapis.com/fcm/send/appareil-lea', 'BNcRdreALRFXTkOOUHK1EtK2wtaz5Ry4YfYCA_0QTpQtUbVlUls0VJXg7A8u-Ts1XbjhazAkj7I99e8QcYP7DkM', 'tBHItJI5svbpez7KI4CCXg', 'Test');
select t.ok((select count(*) = 1 from push_subscriptions), 'client : enregistre son appareil pour les alertes push');
select t.fails($$insert into push_subscriptions (user_id, endpoint, p256dh, auth) values ('33333333-3333-3333-3333-333333333333', 'https://x.test/a', 'BNcRdreALRFXTkOOUHK1EtK2wtaz5Ry4YfYCA_0QTpQtUbVlUls0VJXg7A8u-Ts1XbjhazAkj7I99e8QcYP7DkM', 'tBHItJI5svbpez7KI4CCXg')$$, 'ajout direct d''un appareil interdit (passe par la fonction)');
select t.fails($$select register_push_subscription('javascript:alert(1)', 'BNcRdreALRFXTkOOUHK1EtK2wtaz5Ry4YfYCA_0QTpQtUbVlUls0VJXg7A8u-Ts1XbjhazAkj7I99e8QcYP7DkM', 'tBHItJI5svbpez7KI4CCXg')$$, 'adresse d''alerte invalide refusée');
select t.fails($$select register_push_subscription('https://fcm.googleapis.com/fcm/send/x', 'cle<script>', 'tBHItJI5svbpez7KI4CCXg')$$, 'clé d''appareil invalide refusée');
select t.fails($$select * from push_config$$, 'clés du serveur d''alertes illisibles depuis le site');
select t.fails($$select * from claim_pending_pushes()$$, 'file d''envoi des alertes réservée au serveur');
select t.ok(not has_function_privilege('authenticated', 'public.claim_pending_pushes(uuid)', 'execute') and not has_function_privilege('anon', 'public.claim_pending_pushes(uuid)', 'execute')
  and not has_function_privilege('anon', 'public.register_push_subscription(text, text, text, text)', 'execute'), 'fonctions d''alertes : droits d''exécution limités (serveur ; comptes connectés pour l''enregistrement)');
reset role;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
set role authenticated;
select t.ok((select count(*) = 0 from push_subscriptions) and t.affected($$delete from push_subscriptions$$) = 0, 'autre compte : ne voit ni ne retire les appareils d''autrui');
select register_push_subscription('https://fcm.googleapis.com/fcm/send/appareil-lea', 'BNcRdreALRFXTkOOUHK1EtK2wtaz5Ry4YfYCA_0QTpQtUbVlUls0VJXg7A8u-Ts1XbjhazAkj7I99e8QcYP7DkM', 'tBHItJI5svbpez7KI4CCXg', 'Test');
reset role;
select t.ok((select user_id = '22222222-2222-2222-2222-222222222222' from push_subscriptions where endpoint like '%appareil-lea'), 'appareil partagé : les alertes suivent le compte connecté');
select set_config('request.jwt.claims', '', false);
set role anon;
select t.fails($$select register_push_subscription('https://fcm.googleapis.com/fcm/send/anonyme', 'BNcRdreALRFXTkOOUHK1EtK2wtaz5Ry4YfYCA_0QTpQtUbVlUls0VJXg7A8u-Ts1XbjhazAkj7I99e8QcYP7DkM', 'tBHItJI5svbpez7KI4CCXg')$$, 'visiteur : ne peut pas enregistrer d''appareil');
reset role;
set role service_role;
select t.ok((select count(*) > 0 from claim_pending_pushes()) and (select count(*) = 0 from claim_pending_pushes()), 'serveur : chaque notification récente n''est transmise qu''une fois');
reset role;

-- ===== Statistiques détaillées (interactions des clients) =====
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select track_visit('aaaaaaaa-0000-0000-0000-000000000001', 'view', null, 'map');
select track_visit('aaaaaaaa-0000-0000-0000-000000000001', 'view', null, 'map');
select track_visit('aaaaaaaa-0000-0000-0000-000000000001', 'view', null, 'search');
select track_visit('aaaaaaaa-0000-0000-0000-000000000001', 'share');
select track_visit('aaaaaaaa-0000-0000-0000-000000000001', 'share');
select track_visit('aaaaaaaa-0000-0000-0000-000000000001', 'google');
select track_visit('aaaaaaaa-0000-0000-0000-000000000001', 'reviews');
select track_visit('aaaaaaaa-0000-0000-0000-000000000001', 'story', (select id from stories where caption like 'Nouveau burger%'));
select track_visit('aaaaaaaa-0000-0000-0000-000000000001', 'story_cta', (select id from stories where caption like 'Nouveau burger%'));
select track_visit('aaaaaaaa-0000-0000-0000-000000000001', 'story', gen_random_uuid());
select track_visit('aaaaaaaa-0000-0000-0000-000000000001', 'offer', (select id from promotions where kind = 'student'));
select t.ok(toggle_story_like((select id from stories where caption like 'Nouveau burger%')) = true, 'client : aime une story');
select t.ok(toggle_dish_like('aaaaaaaa-0000-0000-0000-000000000001', 'Le Classique') = true, 'client : aime un plat de la carte');
select t.fails($$select toggle_dish_like('aaaaaaaa-0000-0000-0000-000000000001', 'Plat inventé')$$, 'j''aime sur un plat absent de la carte refusé');
select t.fails($$select track_visit('aaaaaaaa-0000-0000-0000-000000000001', 'piratage')$$, 'évènement inconnu refusé');
select t.ok((select count(*) = 1 from story_likes) and (select count(*) = 1 from dish_likes), 'client : retrouve ses propres « j''aime »');
select t.fails($$select * from merchant_event_visitors$$, 'détail des actions par personne : illisible');
select t.fails($$select * from story_viewers$$, 'personnes ayant vu une story : illisible');
select t.fails($$select * from promo_clicks$$, 'personnes ayant cliqué une offre : illisible');
select t.fails($$insert into story_likes (story_id, user_id) values ((select id from stories where caption like 'Nouveau burger%'), '55555555-5555-5555-5555-555555555555')$$, '« j''aime » au nom d''un autre impossible');
select t.ok(my_merchant_analytics(7) is null, 'client : aucun tableau de bord restaurateur');
delete from follows where merchant_id = 'aaaaaaaa-0000-0000-0000-000000000001';
insert into follows (merchant_id) values ('aaaaaaaa-0000-0000-0000-000000000001');
reset role;
select set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555","role":"authenticated"}', false);
set role authenticated;
select track_visit('aaaaaaaa-0000-0000-0000-000000000001', 'view', null, 'offers');
select t.ok(toggle_story_like((select id from stories where caption like 'Nouveau burger%')) = true and toggle_story_like((select id from stories where caption like 'Nouveau burger%')) = false and toggle_story_like((select id from stories where caption like 'Nouveau burger%')) = true, '« j''aime » / « je n''aime plus » sur une story');
select t.ok(toggle_dish_like('aaaaaaaa-0000-0000-0000-000000000001', 'Le Classique') = true, 'un autre client aime le même plat');
select t.ok(not exists (select 1 from story_likes where user_id <> '55555555-5555-5555-5555-555555555555'), 'ne voit pas les « j''aime » des autres');
reset role;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role authenticated;
select track_visit('aaaaaaaa-0000-0000-0000-000000000001', 'view', null, 'map');
select t.fails($$select toggle_story_like((select id from stories where caption like 'Nouveau burger%'))$$, 'restaurateur : ne peut pas aimer sa propre story');
select t.fails($$select toggle_dish_like('aaaaaaaa-0000-0000-0000-000000000001', 'Le Classique')$$, 'restaurateur : ne peut pas aimer ses propres plats');
create temp table a as select my_merchant_analytics(7) j;
reset role;
select t.ok((select (j #>> '{sources,map}')::int = 1 and (j #>> '{sources,search}')::int = 1 and (j #>> '{sources,offers}')::int = 1 from a),
  'provenance des visites : carte 1, recherche 1, offres 1 (chaque personne comptée une fois ; restaurateur ignoré)');
select t.ok((select (j #>> '{totals,shares}')::int = 1 and (j #>> '{totals,google}')::int = 1 and (j #>> '{totals,reviews_tab}')::int = 1 from a),
  'partages, lien Google, onglet Avis : comptés une fois par personne');
select t.ok((select (j #>> '{totals,story_likes}')::int = 2 and (j #>> '{totals,story_cta}')::int = 1 and (j #>> '{totals,offer_clicks}')::int = 1
  and (j #>> '{totals,dish_likes}')::int = 2 and (j #>> '{totals,lost_followers}')::int = 1 from a),
  'totaux : 2 « j''aime » de story, 1 fiche ouverte depuis une story, 1 clic sur une offre, 2 « j''aime » de plat, 1 désabonnement');
select t.ok((select exists (select 1 from jsonb_array_elements(j -> 'stories') x where x ->> 'caption' like 'Nouveau burger%'
  and (x ->> 'views')::int = 1 and (x ->> 'likes')::int = 2 and (x ->> 'clicks')::int = 1) from a), 'par story : 1 vue, 2 « j''aime », 1 clic vers la fiche');
select t.ok((select exists (select 1 from jsonb_array_elements(j -> 'promos') x where x ->> 'kind' = 'student' and (x ->> 'clicks')::int = 1) from a), 'par offre : 1 clic');
select t.ok((select j -> 'dishes' = '[{"dish": "Le Classique", "likes": 2}]'::jsonb from a), 'plats les plus aimés : « Le Classique » (2)');
select t.ok((select jsonb_array_length(j -> 'hours') = 24 and (select sum(v::int) from jsonb_array_elements_text(j -> 'hours') v) = 6 from a), 'heures de consultation : 24 tranches, 6 vues (restaurateur exclu)');
select t.ok((select jsonb_array_length(j -> 'daily') = 7 and (j #>> '{period,days}')::int = 7 and j ? 'previous' from a), 'série de 7 jours et période précédente pour comparer');
drop table a;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role authenticated;
select t.ok((my_merchant_analytics(500) #>> '{period,days}')::int = 90, 'période limitée à 90 jours');
reset role;
select set_config('request.jwt.claims', '', false);
set role anon;
select t.fails($$select track_visit('aaaaaaaa-0000-0000-0000-000000000001', 'view', null, 'link')$$, 'visiteur sans compte : visite non comptée (appel refusé)');
select t.ok((select likes = 2 from dish_like_counts('aaaaaaaa-0000-0000-0000-000000000001') where dish = 'Le Classique'), 'nombre de « j''aime » des plats visible par tous');
select t.fails($$select toggle_story_like((select id from stories where caption like 'Nouveau burger%'))$$, 'visiteur : ne peut pas aimer');
select t.fails($$select my_merchant_analytics(7)$$, 'visiteur : aucun accès aux statistiques');
reset role;
select t.ok((select count(*) = 0 from merchant_event_visitors where event = 'from_link'), 'visite sans compte : aucune trace');
-- Compte supprimé alors qu'il suit un restaurant : suppression possible, pas compté comme désabonnement
select set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555","role":"authenticated"}', false);
set role authenticated; insert into follows (merchant_id) values ('aaaaaaaa-0000-0000-0000-000000000001'); reset role;
delete from auth.users where id = '55555555-5555-5555-5555-555555555555';
select t.ok((select count(*) = 1 from merchant_event_visitors where event = 'unfollow') and not exists (select 1 from story_likes where user_id = '55555555-5555-5555-5555-555555555555'),
  'suppression d''un compte abonné : réussie, ses « j''aime » effacés, pas compté comme désabonnement');

-- ===== Sexe et âge (inscription en étapes) et public des restaurants =====
insert into auth.users (id, email, raw_user_meta_data) values
  ('66666666-6666-6666-6666-000000000001', 'v1@etu.fr', ('{"first_name":"Inès","gender":"female","birth_year":"' || (extract(year from now())::int - 20) || '"}')::jsonb),
  ('66666666-6666-6666-6666-000000000002', 'v2@etu.fr', ('{"first_name":"Tom","gender":"male","birth_year":"' || (extract(year from now())::int - 30) || '"}')::jsonb),
  ('66666666-6666-6666-6666-000000000003', 'v3@etu.fr', ('{"first_name":"Sam","gender":"robot","birth_year":"' || (extract(year from now())::int - 12) || '"}')::jsonb),
  ('66666666-6666-6666-6666-000000000004', 'v4@etu.fr', '{"first_name":"Lou","gender":"other","birth_year":"1800"}'),
  ('66666666-6666-6666-6666-000000000005', 'v5@etu.fr', '{"first_name":"Max","birth_year":"abc"}');
select t.ok((select gender = 'female' and birth_year = extract(year from now())::int - 20 from profiles where id = '66666666-6666-6666-6666-000000000001'), 'inscription : sexe et année de naissance repris');
select t.ok((select gender is null and birth_year is null from profiles where id = '66666666-6666-6666-6666-000000000003'), 'inscription : sexe inconnu et moins de 15 ans → non renseignés');
select t.ok((select gender = 'other' and birth_year is null from profiles where id = '66666666-6666-6666-6666-000000000004'), 'inscription : année absurde (1800) ignorée');
select t.ok((select gender is null and birth_year is null from profiles where id = '66666666-6666-6666-6666-000000000005'), 'inscription : valeurs mal formées ignorées');
select set_config('request.jwt.claims', '{"sub":"66666666-6666-6666-6666-000000000005","role":"authenticated"}', false);
set role authenticated;
select t.ok(t.affected($$update profiles set gender = 'male', birth_year = 2000 where id = '66666666-6666-6666-6666-000000000005'$$) = 1, 'chacun précise son sexe et son âge');
select t.fails($$update profiles set gender = 'robot' where id = '66666666-6666-6666-6666-000000000005'$$, 'sexe hors liste refusé');
select t.ok(t.affected($$update profiles set gender = 'female' where id = '66666666-6666-6666-6666-000000000001'$$) = 0, 'impossible de modifier le sexe de quelqu''un d''autre');
select t.ok((select count(*) = 1 from profiles), 'on ne lit que son propre profil (pas le sexe ni l''âge des autres)');
reset role;
-- Public d'un restaurant : rien en dessous de 5 personnes, puis des totaux
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role authenticated;
select t.ok((select my_merchant_analytics(7) -> 'audience' = 'null'::jsonb), 'public du restaurant : rien en dessous de 5 personnes');
reset role;
insert into merchant_visitors (merchant_id, day, visitor_id)
  select 'aaaaaaaa-0000-0000-0000-000000000001', (now() at time zone 'Europe/Paris')::date, id from profiles where id::text like '66666666-%' on conflict do nothing;
set role authenticated;
select t.ok((select a ->> 'female' = '1' and a ->> 'male' = '2' and a ->> 'other' = '1' and (a ->> 'age_18_24')::int = 1 and (a ->> 'age_25_34')::int >= 1 and (a ->> 'total')::int >= 5
  from (select my_merchant_analytics(7) -> 'audience' a) x), 'public du restaurant : totaux par sexe et tranche d''âge à partir de 5 personnes');
select t.ok((select not (my_merchant_analytics(7) -> 'audience' ? 'visitors') and jsonb_typeof(my_merchant_analytics(7) -> 'audience' -> 'total') = 'number'), 'public du restaurant : aucun identifiant, seulement des nombres');
reset role;
select set_config('request.jwt.claims', '', false);

-- ===== Revue de sécurité : photos des fiches, plafond des statistiques, tables internes =====
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role authenticated;
select t.fails($$update merchants set photos_urls = '{https://pistage.example/pixel.png}' where id = 'aaaaaaaa-0000-0000-0000-000000000001'$$, 'photo : adresse d''un site tiers refusée (pas de pistage des visiteurs)');
select t.fails($$update merchants set photos_urls = '{https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/photos/aaaaaaaa-0000-0000-0000-000000000002/b.jpg}' where id = 'aaaaaaaa-0000-0000-0000-000000000001'$$, 'photo : photo du dossier d''une autre fiche refusée');
select t.fails($$update merchants set photos_urls = '{javascript:alert(1)}' where id = 'aaaaaaaa-0000-0000-0000-000000000001'$$, 'photo : adresse « javascript: » refusée');
select t.fails($$update merchants set photos_urls = '{https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/photos/aaaaaaaa-0000-0000-0000-000000000001/../x.jpg}' where id = 'aaaaaaaa-0000-0000-0000-000000000001'$$, 'photo : chemin détourné (« ../ ») refusé');
select t.ok(t.affected($$update merchants set photos_urls = '{https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/photos/aaaaaaaa-0000-0000-0000-000000000001/c-2.webp,http://localhost:54321/storage/v1/object/public/photos/aaaaaaaa-0000-0000-0000-000000000001/d.jpg}' where id = 'aaaaaaaa-0000-0000-0000-000000000001'$$) = 1, 'photo : photos du dossier de sa fiche acceptées');
select t.ok(t.affected($$update merchants set description = description || ' ' where id = 'aaaaaaaa-0000-0000-0000-000000000001'$$) = 1, 'fiche : modification sans toucher aux photos acceptée');
select t.fails($$select * from visit_budget$$, 'restaurateur : plafond des statistiques illisible');
select t.fails($$select * from maintenance_runs$$, 'restaurateur : suivi du ménage illisible');
reset role;
create temporary table t_menu as select coalesce(sum(menu_views), 0) as n from merchant_stats where merchant_id = 'aaaaaaaa-0000-0000-0000-000000000001';
grant select on t_menu to public;
insert into auth.users (id, email, raw_user_meta_data) values ('77777777-7777-7777-7777-777777777777', 'robot@etu.fr', '{"first_name":"Robot"}');
select set_config('request.jwt.claims', '{"sub":"77777777-7777-7777-7777-777777777777","role":"authenticated"}', false);
set role authenticated;
do $$ begin perform track_visit('aaaaaaaa-0000-0000-0000-000000000001', 'menu') from generate_series(1, 80); end $$;
select t.fails($$select * from visit_budget$$, 'client : plafond des statistiques illisible');
select t.fails($$insert into visit_budget (merchant_id, day, visitor_id) values ('aaaaaaaa-0000-0000-0000-000000000001', current_date, '77777777-7777-7777-7777-777777777777')$$, 'client : plafond non modifiable');
reset role;
select t.ok((select coalesce(sum(menu_views), 0) from merchant_stats where merchant_id = 'aaaaaaaa-0000-0000-0000-000000000001') - (select n from t_menu) = 50, 'statistiques : 80 appels d''une même personne → 50 comptés au plus par jour (chiffres impossibles à gonfler)');
select set_config('request.jwt.claims', '', false);
set role anon;
select t.fails($$select * from visit_budget$$, 'visiteur : plafond des statistiques illisible');
select t.fails($$select * from maintenance_runs$$, 'visiteur : suivi du ménage illisible');
reset role;
delete from auth.users where id = '77777777-7777-7777-7777-777777777777';
select t.ok((select count(*) = 0 from visit_budget where visitor_id = '77777777-7777-7777-7777-777777777777'), 'compte supprimé : son plafond de statistiques aussi');

-- ===== Inscription des clients sans code (fonction client-signup) : plafond des tentatives =====
select set_config('request.jwt.claims', '', false);
set role anon;
select t.fails($$select * from signup_attempts$$, 'visiteur : tentatives d''inscription illisibles');
select t.fails($$select signup_attempt('empreinte-visiteur-0001', 'signup')$$, 'visiteur : ne peut pas enregistrer ou contourner le plafond des inscriptions');
reset role;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role authenticated;
select t.fails($$select * from signup_attempts$$, 'restaurateur : tentatives d''inscription illisibles');
select t.fails($$insert into signup_attempts (ip_hash, kind) values ('empreinte-connecte-001', 'signup')$$, 'compte connecté : tentatives non modifiables');
select t.fails($$select signup_attempt('empreinte-connecte-001', 'signup')$$, 'compte connecté : plafond des inscriptions réservé au serveur');
reset role;
set role service_role;
create temp table t_signup as select signup_attempt('empreinte-campus-0001', 'signup') as ok from generate_series(1, 32);
select t.ok((select count(*) filter (where ok) = 30 and count(*) filter (where not ok) = 2 from t_signup), 'serveur : 30 inscriptions par heure depuis une même connexion, puis refus (salle de cours derrière le wifi du campus : assez)');
select t.ok(signup_attempt('empreinte-autre-00001', 'signup') and signup_attempt('empreinte-campus-0001', 'check'), 'serveur : une autre connexion, ou une simple vérification d''adresse, reste possible');
select t.fails($$select signup_attempt('empreinte-campus-0001', 'admin')$$, 'serveur : type de tentative inconnu refusé');
reset role;
select t.ok(not has_table_privilege('anon', 'signup_attempts', 'select') and not has_function_privilege('anon', 'signup_attempt(text, text)', 'execute')
  and not has_function_privilege('authenticated', 'signup_attempt(text, text)', 'execute'), 'droits : table et plafond inaccessibles aux visiteurs et aux comptes');
delete from signup_attempts;

-- ===== Paiement Whop : formules, interrupteur démonstration / Whop, abonnement tenu par le serveur =====
set role anon;
select t.ok((select count(*) = 5 and sum(price_cents) = 2900 + 29000 + 7900 + 79000 + 4500 from billing_plans), 'formules : 5 tarifs (Essentiel, Premium × mois, année ; option carte de fidélité au mois) lisibles par tous');
select t.fails($$select whop_plan_id from billing_plans$$, 'formules : l''identifiant du tarif Whop n''est pas exposé');
select t.ok((select not whop_live from billing_settings), 'réglages : interrupteur « paiement Whop » lisible (fermé par défaut)');
select t.fails($$select whop_account_id from billing_settings$$, 'réglages : identifiant du compte Whop non exposé');
select t.fails($$update billing_plans set price_cents = 100$$, 'formules : prix non modifiables par un visiteur');
select t.fails($$select * from whop_events$$, 'notifications Whop : illisibles par un visiteur');
reset role;
set role service_role;
select t.fails($$update billing_settings set whop_live = true$$, 'réglages : paiement Whop impossible à ouvrir sans identifiant de compte « biz_… »');
select t.fails($$update billing_plans set whop_plan_id = 'prod_123456' where key = 'premium_year'$$, 'formules : identifiant Whop au mauvais format refusé');
update billing_plans set whop_plan_id = 'plan_PremYear1234' where key = 'premium_year';
update billing_settings set whop_live = true, whop_account_id = 'biz_Test123456';
insert into whop_events (id, type) values ('msg_1', 'membership.activated');
select t.fails($$insert into whop_events (id, type) values ('msg_1', 'membership.activated')$$, 'notification Whop rejouée : refusée (déjà traitée)');
reset role;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
set role authenticated;
select t.fails($$insert into merchant_subscriptions (merchant_id, plan, period) values ('aaaaaaaa-0000-0000-0000-000000000002', 'premium', 'year')$$, 'paiement Whop ouvert : l''abonnement de démonstration n''est plus possible');
select t.fails($$insert into merchant_subscriptions (merchant_id, mode, whop_membership_id) values ('aaaaaaaa-0000-0000-0000-000000000002', 'whop', 'mem_Fake12345')$$, 'abonnement Whop impossible à déclarer soi-même');
reset role;
set role service_role;
insert into merchant_subscriptions (merchant_id, mode, plan, period, whop_membership_id, current_period_end, manage_url)
values ('aaaaaaaa-0000-0000-0000-000000000002', 'whop', 'premium', 'year', 'mem_Nina123456', now() + interval '1 year', 'https://whop.com/billing/manage');
reset role;
set role authenticated;
select t.ok((select plan = 'premium' and period = 'year' and mode = 'whop' and not cancel_at_period_end from merchant_subscriptions), 'restaurateur : voit son abonnement Whop (formule, période), et seulement le sien');
select t.fails($$update merchant_subscriptions set cancel_at_period_end = true$$, 'restaurateur : ne modifie pas son abonnement lui-même (passe par le serveur)');
reset role;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role service_role;
update merchant_subscriptions set status = 'past_due' where merchant_id = 'aaaaaaaa-0000-0000-0000-000000000001';
select t.ok((select status = 'published' from merchants where id = 'aaaaaaaa-0000-0000-0000-000000000001'), 'paiement refusé (Whop réessaie) : la fiche reste en ligne');
update merchant_subscriptions set status = 'canceled' where merchant_id = 'aaaaaaaa-0000-0000-0000-000000000001';
select t.ok((select status = 'draft' and published_at is not null from merchants where id = 'aaaaaaaa-0000-0000-0000-000000000001'), 'abonnement terminé : la fiche repasse en brouillon (retirée de la carte)');
reset role;
set role authenticated;
select t.fails($$update merchants set status = 'published' where id = 'aaaaaaaa-0000-0000-0000-000000000001'$$, 'abonnement terminé : republication refusée');
reset role;
set role service_role;
update merchant_subscriptions set status = 'active' where merchant_id = 'aaaaaaaa-0000-0000-0000-000000000001';
update billing_settings set whop_live = false;
reset role;
set role authenticated;
select t.ok(t.affected($$update merchants set status = 'published' where id = 'aaaaaaaa-0000-0000-0000-000000000001'$$) = 1, 'nouvel abonnement actif : le restaurateur republie sa fiche');
reset role;
select t.ok(not has_table_privilege('authenticated', 'merchant_subscriptions', 'update') and not has_table_privilege('authenticated', 'merchant_subscriptions', 'delete')
  and not has_table_privilege('authenticated', 'whop_events', 'insert') and not has_table_privilege('authenticated', 'billing_settings', 'update'), 'droits : abonnement, réglages et notifications Whop modifiables par le serveur seulement');

-- ===== Masquage, modération, suppression =====
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role authenticated;
select t.fails($$delete from merchants where id = 'aaaaaaaa-0000-0000-0000-000000000001'$$, 'restaurateur : suppression directe de la fiche impossible (passe par la suppression du compte)');
update merchants set is_open = false where id = 'aaaaaaaa-0000-0000-0000-000000000001';
reset role;
select set_config('request.jwt.claims', '', false);
set role anon;
select t.ok((select count(*) = 0 from merchants), 'fiche masquée par le restaurateur (is_open = false) : invisible');
reset role;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', false);
set role authenticated; update merchants set is_open = true; reset role;
set role service_role; update merchants set status = 'suspended' where id = 'aaaaaaaa-0000-0000-0000-000000000001'; reset role;
set role authenticated;
select t.fails($$update merchants set status = 'published' where id = 'aaaaaaaa-0000-0000-0000-000000000001'$$, 'fiche suspendue par la modération : le restaurateur ne peut pas la republier');
reset role;
delete from auth.users where id = '11111111-1111-1111-1111-111111111111';
select t.ok((select count(*) = 0 from profiles where id = '11111111-1111-1111-1111-111111111111') and (select count(*) = 0 from merchants where id = 'aaaaaaaa-0000-0000-0000-000000000001')
  and (select count(*) = 0 from merchant_private where merchant_id = 'aaaaaaaa-0000-0000-0000-000000000001')
  and (select count(*) = 0 from follows) and (select count(*) = 0 from merchant_stats) and (select count(*) = 0 from merchant_visitors)
  and (select count(*) = 0 from stories) and (select count(*) = 0 from promotions) and (select count(*) = 0 from merchant_subscriptions where merchant_id = 'aaaaaaaa-0000-0000-0000-000000000001')
  and (select count(*) = 0 from reviews) and (select count(*) = 0 from notifications)
  and (select count(*) = 0 from merchant_event_visitors) and (select count(*) = 0 from merchant_view_hours) and (select count(*) = 0 from story_viewers)
  and (select count(*) = 0 from story_likes) and (select count(*) = 0 from dish_likes) and (select count(*) = 0 from promo_clicks) and (select count(*) = 0 from push_subscriptions where user_id = '11111111-1111-1111-1111-111111111111'), 'suppression du compte : profil, fiche, SIRET, abonnement, abonnés, statistiques, stories, promotions, avis et notifications supprimés');
select t.ok((select count(*) = 3 from pg_publication_tables where pubname = 'supabase_realtime' and tablename in ('merchants', 'stories', 'notifications'))
  and not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'reviews'), 'temps réel : merchants, stories et notifications ; les avis ne sont plus diffusés en direct');
select t.ok(not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.prosecdef and has_function_privilege('anon', p.oid, 'execute')), 'aucune fonction SECURITY DEFINER appelable par un visiteur via l''API');
select t.ok((select bool_and(c.relrowsecurity) and count(*) = (select count(*) from pg_tables where schemaname = 'public')
  from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'public' and c.relkind = 'r'), 'RLS activée sur TOUTES les tables publiques');


-- ===== Renforcement du 29 octobre 2026 : sessions, ménage, saisies, fichiers, réglages, fonctions privilégiées =====
reset role;
select set_config('request.jwt.claims', '', false);
insert into auth.users (id, email, encrypted_password, raw_user_meta_data) values
  ('55555555-5555-5555-5555-555555555555', 'sam@resto.fr', '$2a$10$hash', '{"role":"merchant","first_name":"Sam"}'),
  ('66666666-6666-6666-6666-666666666666', 'ines@etu.fr', '$2a$10$hash', '{"role":"student","first_name":"Inès"}');
-- Sessions : récente, inutilisée depuis 31 jours, ouverte il y a 181 jours (même utilisée hier)
insert into auth.sessions (id, user_id, created_at, updated_at, refreshed_at) values
  ('5e550000-0000-0000-0000-000000000001', '66666666-6666-6666-6666-666666666666', now() - interval '2 days', now() - interval '1 hour', (now() at time zone 'UTC') - interval '1 hour'),
  ('5e550000-0000-0000-0000-000000000002', '66666666-6666-6666-6666-666666666666', now() - interval '40 days', now() - interval '31 days', (now() at time zone 'UTC') - interval '31 days'),
  ('5e550000-0000-0000-0000-000000000003', '66666666-6666-6666-6666-666666666666', now() - interval '181 days', now() - interval '1 day', (now() at time zone 'UTC') - interval '1 day');
select set_config('request.jwt.claims', '{"sub":"66666666-6666-6666-6666-666666666666","role":"authenticated"}', false);
set role authenticated;
select t.fails($$select public.expire_sessions()$$, 'sessions : un utilisateur ne peut pas lancer l''expiration des sessions');
reset role;
set role service_role;
select t.ok(public.expire_sessions() = 2, 'sessions : inutilisée depuis 30 jours ou ouverte depuis plus de 180 jours → déconnectée (2 sur 3)');
reset role;
select t.ok((select array_agg(id::text) = array['5e550000-0000-0000-0000-000000000001'] from auth.sessions where user_id = '66666666-6666-6666-6666-666666666666'), 'sessions : la session récente est conservée');
select t.fails($$select public.expire_sessions(0, 10)$$, 'sessions : durées invalides refusées');

-- Comptes jamais confirmés : supprimés après 7 jours (les confirmés et les récents restent)
alter table auth.users add column if not exists email_confirmed_at timestamptz, add column if not exists created_at timestamptz not null default now();
insert into auth.users (id, email, raw_user_meta_data, created_at, email_confirmed_at) values
  ('88888888-8888-8888-8888-888888888881', 'vieux-jamais-confirme@etu.fr', '{"first_name":"Vieux"}', now() - interval '8 days', null),
  ('88888888-8888-8888-8888-888888888882', 'recent-pas-confirme@etu.fr', '{"first_name":"Récent"}', now() - interval '2 days', null),
  ('88888888-8888-8888-8888-888888888883', 'ancien-confirme@etu.fr', '{"first_name":"Ancien"}', now() - interval '300 days', now() - interval '300 days');
set role authenticated;
select t.fails($$select public.purge_unconfirmed_users()$$, 'comptes non confirmés : suppression interdite à un utilisateur');
reset role;
set role service_role;
select t.ok(public.purge_unconfirmed_users() = 1, 'comptes non confirmés depuis plus de 7 jours : supprimés (1)');
reset role;
select t.ok((select array_agg(email order by email) = array['ancien-confirme@etu.fr', 'recent-pas-confirme@etu.fr'] from auth.users where id::text like '88888888%')
  and not exists (select 1 from profiles where id = '88888888-8888-8888-8888-888888888881'), 'comptes non confirmés : le récent et le confirmé restent ; le profil du supprimé part avec lui');

-- Jeton du ménage nocturne
set role anon;
select t.fails($$select public.check_cron_token('x')$$, 'ménage : un visiteur ne peut pas tester le jeton');
select t.fails($$select value from private.app_secrets$$, 'ménage : jeton illisible pour un visiteur');
reset role;
select set_config('request.jwt.claims', '{"sub":"66666666-6666-6666-6666-666666666666","role":"authenticated"}', false);
set role authenticated;
select t.fails($$select value from private.app_secrets$$, 'ménage : jeton illisible pour une personne connectée');
reset role;
select set_config('test.token', (select value from private.app_secrets where name = 'purge_token'), false);
set role service_role;
select t.ok(public.check_cron_token(current_setting('test.token')) and not public.check_cron_token(repeat('0', 64)) and not public.check_cron_token(null) and not public.check_cron_token(''),
  'ménage : seul le bon jeton (64 caractères tirés au hasard) est accepté');
reset role;

-- Saisies vérifiées par la base
insert into merchants (id, user_id, name, category) values ('aaaaaaaa-0000-0000-0000-000000000005', '55555555-5555-5555-5555-555555555555', 'Chez Sam', 'burger');
select t.fails($$insert into promotions (merchant_id, kind, title, ends_at) values ('aaaaaaaa-0000-0000-0000-000000000005', 'other', 'Offre sans fin', now() + interval '2 years')$$, 'promotion : date de fin à plus d''un an refusée');
select t.ok(t.affected($$insert into promotions (merchant_id, kind, title, ends_at) values ('aaaaaaaa-0000-0000-0000-000000000005', 'other', 'Offre du mois', now() + interval '30 days')$$) = 1, 'promotion : date de fin dans l''année acceptée');
select set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555","role":"authenticated"}', false);
set role authenticated;
update merchants set honor_at = '2001-01-01' where id = 'aaaaaaaa-0000-0000-0000-000000000005';
reset role;
select t.ok((select honor_at > now() - interval '1 minute' from merchants where id = 'aaaaaaaa-0000-0000-0000-000000000005'), 'attestation sur l''honneur : datée par la base, pas par le navigateur');
select set_config('test.honor', (select honor_at::text from merchants where id = 'aaaaaaaa-0000-0000-0000-000000000005'), false);
set role authenticated;
update merchants set honor_at = '2099-01-01' where id = 'aaaaaaaa-0000-0000-0000-000000000005';
reset role;
select t.ok((select honor_at::text = current_setting('test.honor') from merchants where id = 'aaaaaaaa-0000-0000-0000-000000000005'), 'attestation sur l''honneur : sa date ne peut plus être changée');
insert into notifications (id, user_id, kind, title) values ('bbbbbbbb-0000-0000-0000-00000000000a', '66666666-6666-6666-6666-666666666666', 'promo', 'Nouvelle offre');
select set_config('request.jwt.claims', '{"sub":"66666666-6666-6666-6666-666666666666","role":"authenticated"}', false);
set role authenticated;
update notifications set read_at = '1999-01-01' where id = 'bbbbbbbb-0000-0000-0000-00000000000a';
reset role;
select t.ok((select read_at > now() - interval '1 minute' from notifications where id = 'bbbbbbbb-0000-0000-0000-00000000000a'), 'notification : date de lecture posée par la base');

-- Fichiers : extension et nombre maximal par compte
select set_config('request.jwt.claims', '{"sub":"66666666-6666-6666-6666-666666666666","role":"authenticated"}', false);
set role authenticated;
select t.fails($$insert into storage.objects (bucket_id, name) values ('avatars', '66666666-6666-6666-6666-666666666666/portrait.svg')$$, 'photo de profil : fichier SVG refusé (extension)');
select t.fails($$insert into storage.objects (bucket_id, name) values ('avatars', '66666666-6666-6666-6666-666666666666/portrait')$$, 'photo de profil : fichier sans extension refusé');
select t.ok((select sum(t.affected(format($q$insert into storage.objects (bucket_id, name) values ('avatars', '66666666-6666-6666-6666-666666666666/p%s.jpg')$q$, i))) = 5 from generate_series(1, 5) i), 'photo de profil : 5 fichiers acceptés');
select t.fails($$insert into storage.objects (bucket_id, name) values ('avatars', '66666666-6666-6666-6666-666666666666/p6.jpg')$$, 'photo de profil : 6e fichier refusé (5 au plus par compte)');
reset role;
select set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555","role":"authenticated"}', false);
set role authenticated;
select t.fails($$insert into storage.objects (bucket_id, name) values ('documents', 'aaaaaaaa-0000-0000-0000-000000000005/kbis--1--kbis.exe')$$, 'justificatif : fichier .exe refusé');
select t.fails($$insert into storage.objects (bucket_id, name) values ('photos', 'aaaaaaaa-0000-0000-0000-000000000005/page.html')$$, 'photo de fiche : fichier HTML refusé');
select t.ok(t.affected($$insert into storage.objects (bucket_id, name) values ('documents', 'aaaaaaaa-0000-0000-0000-000000000005/kbis--1--kbis.PDF')$$) = 1, 'justificatif : PDF accepté (majuscules comprises)');
reset role;

-- Réglages de l'application : lisibles par le serveur seul
set role anon;
select t.fails($$select * from app_settings$$, 'réglages : illisibles pour un visiteur');
reset role;
set role authenticated;
select t.fails($$update app_settings set client_email_confirmation = true$$, 'réglages : non modifiables par une personne connectée');
reset role;
set role service_role;
select t.ok((select client_email_confirmation = false from app_settings), 'réglages : confirmation par e-mail des clients désactivée tant que l''envoi d''e-mails n''est pas réglé');
reset role;

-- Fonctions à droits élevés rangées dans « private » : l'API n'expose que des relais sans privilège
select t.ok(not exists (select 1 from pg_proc p where p.pronamespace = 'public'::regnamespace and p.prosecdef
  and (has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('authenticated', p.oid, 'execute'))),
  'aucune fonction SECURITY DEFINER exposée par l''API, ni aux visiteurs ni aux personnes connectées');
select set_config('request.jwt.claims', '', false);
set role anon;
select public.track_site_event('visit', '77777777-7777-7777-7777-777777777777', 'ios', false);
select t.fails($$select public.team_dashboard(30)$$, 'tableau de bord de l''équipe : fermé aux visiteurs');
reset role;
select t.ok((select count(*) = 1 from site_events where visitor_id = '77777777-7777-7777-7777-777777777777'), 'visites du site : toujours comptées via le relais public');
select set_config('request.jwt.claims', '{"sub":"66666666-6666-6666-6666-666666666666","role":"authenticated"}', false);
set role authenticated;
select public.accept_terms('2026-10-29');
select t.ok(not public.is_team_admin(), 'membre de l''équipe : contrôle toujours disponible (faux pour une cliente)');
select t.fails($$select public.team_dashboard(30)$$, 'tableau de bord de l''équipe : refusé à une cliente');
reset role;
select t.ok((select terms_version = '2026-10-29' and terms_accepted_at is not null from profiles where id = '66666666-6666-6666-6666-666666666666'), 'acceptation des conditions : toujours enregistrée via le relais public');
select set_config('request.jwt.claims', '', false);

-- ===== Bugs vus sur les appareils (tableau de bord de l'équipe) =====
set role anon;
select public.report_client_error('js', 'carte', 'TypeError: x is null pour lea@exemple.fr, id 3f2b1c4d-1111-2222-3333-444455556666, jeton eyJhbGciOiJIUzI1NiJ9.abc.def',
  'https://flashmiam.fr/?r=abc&token=secret:4521:13', 'at f (https://flashmiam.fr/?r=abc:4521:13)', '/?r=secret#x', 'ios', 'Safari 18', 'e485bcb0123');
select public.report_client_error('js', 'carte', 'TypeError: x is null pour lea@exemple.fr, id 3f2b1c4d-1111-2222-3333-444455556666, jeton eyJhbGciOiJIUzI1NiJ9.abc.def',
  'https://flashmiam.fr/:4600:2', null, '/', 'android', 'Chrome 131', 'zzz');
select public.report_client_error('server', 'carte', 'POST /functions/v1/menu-scan → 502 · numéro 0612345678', null, null, '/', 'desktop', 'Firefox 133', null);
select public.report_client_error('nimporte', 'carte', 'ignoré');
select public.report_client_error('js', 'carte', '   ');
select t.fails($$select * from client_errors$$, 'bugs : illisibles pour un visiteur');
reset role;
select t.ok((select count(*) = 2 from client_errors), 'bugs : un même bug (même message, même fichier, autre ligne) compté sur une seule ligne ; entrées invalides ignorées');
select t.ok((select occurrences = 2 and platforms = '{"ios": 1, "android": 1}'::jsonb and releases = '{"e485bcb": 1, "inconnue": 1}'::jsonb and pages = '{"/": 2}'::jsonb
             from client_errors where kind = 'js'), 'bugs : appareils, versions et pages comptés, sans paramètres d''adresse');
select t.ok((select message !~ 'lea@exemple|3f2b1c4d|eyJhbG' and message ~ '\[e-mail\]' and message ~ '\[id\]' and message ~ '\[jeton\]'
             and source !~ 'secret|token' and stack !~ 'abc' from client_errors where kind = 'js'), 'bugs : e-mail, identifiant, jeton et paramètres d''adresse effacés par la base');
select t.ok((select message !~ '0612345678' and message ~ '502' from client_errors where kind = 'server'), 'bugs : numéros longs effacés, codes d''erreur gardés');
select t.ok((select signed_in = 0 from client_errors where kind = 'server'), 'bugs : aucun compte relié (seulement « connecté ou non »)');
select set_config('request.jwt.claims', '{"sub":"66666666-6666-6666-6666-666666666666","role":"authenticated"}', false);
set role authenticated;
select public.report_client_error('promise', 'app', 'Erreur de l''inscription', null, null, '/app/inscription/', 'android', 'Chrome 131', null);
select t.fails($$select * from client_errors$$, 'bugs : illisibles pour une personne connectée');
select t.fails($$select public.team_error_triage((select md5('x')), 'resolved')$$, 'suivi des bugs : refusé à une cliente');
select t.fails($$insert into error_triage (fingerprint, status) values (md5('x'), 'ignored')$$, 'suivi des bugs : aucune écriture directe');
reset role;
select t.ok((select signed_in = 1 from client_errors where kind = 'promise'), 'bugs : « avec un compte connecté » compté');
-- Membre de l'équipe : tableau de bord complet et suivi des bugs
insert into team_admins (user_id) values ('66666666-6666-6666-6666-666666666666');
select set_config('test.bug', (select fingerprint from client_errors where kind = 'server'), false);
set role authenticated;
select t.ok((select d ? 'errors' and d ? 'error_list' and d ? 'health' and d ? 'merchant_funnel' and d ? 'activity' and d ? 'visits' and d ? 'accounts'
             and (d -> 'errors' ->> 'occurrences')::int = 4 and jsonb_array_length(d -> 'error_list') = 3 and jsonb_array_length(d -> 'errors_daily') = 30
             from (select public.team_dashboard(30) d) x), 'tableau de bord : chiffres existants et nouveaux (bugs, santé, entonnoirs, activité) pour l''équipe');
select t.ok((select bool_or(a ->> 'email' = 'nina@resto.fr' and a ->> 'restaurant' = 'Chez Nina' and a ->> 'owner' = 'Nina')
                    and bool_and(a ? 'email')
             from jsonb_array_elements(public.team_dashboard(30) -> 'merchant_accounts') a), 'tableau de bord : restaurateurs inscrits avec e-mail, responsable et restaurant');
select t.ok((select bool_or(a ->> 'type' = 'merchant_signup' and a ->> 'detail' = 'nina@resto.fr' and a ->> 'label' = 'Chez Nina')
                    and not bool_or(a ->> 'type' = 'client_signup' and a ->> 'detail' is not null)
             from jsonb_array_elements(public.team_dashboard(30) -> 'activity') a), 'activité : nouveau restaurateur avec e-mail et restaurant (rien pour un client)');
select public.team_error_triage(current_setting('test.bug'), 'resolved');
select t.ok((select count(*) = 1 from (select jsonb_array_elements(public.team_dashboard(30) -> 'error_list') b) x where (b ->> 'open')::boolean = false),
  'suivi des bugs : marqué corrigé par l''équipe');
select t.fails($$select public.team_error_triage('pas-une-empreinte', 'resolved')$$, 'suivi des bugs : empreinte invalide refusée');
select t.fails($$select public.team_error_triage(md5('x'), 'supprimé')$$, 'suivi des bugs : état inconnu refusé');
reset role;
update error_triage set updated_at = now() - interval '1 hour';
set role anon;
select public.report_client_error('server', 'carte', 'POST /functions/v1/menu-scan → 500 · numéro 0699999999', null, null, '/', 'desktop', 'Firefox 133', null);
reset role;
set role authenticated;
select t.ok((select (b ->> 'reappeared')::boolean and (b ->> 'open')::boolean from (select jsonb_array_elements(public.team_dashboard(30) -> 'error_list') b) x where b ->> 'kind' = 'server'),
  'suivi des bugs : un bug corrigé qui revient est signalé « réapparu »');
select public.team_error_triage(current_setting('test.bug'), null);
reset role;
select t.ok(not exists (select 1 from error_triage), 'suivi des bugs : bug rouvert');
-- ===== Restaurants vus par l'équipe (fiche complète, justificatifs) et modération des avis =====
insert into reviews (id, merchant_id, user_id, rating, comment) values
  ('cccccccc-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000002', '66666666-6666-6666-6666-666666666666', 1, 'Avis à modérer'),
  ('cccccccc-0000-0000-0000-000000000002', 'aaaaaaaa-0000-0000-0000-000000000002', '33333333-3333-3333-3333-333333333333', 2, 'Avis à supprimer');
update reviews set reported_at = now() where id in ('cccccccc-0000-0000-0000-000000000001', 'cccccccc-0000-0000-0000-000000000002');
insert into storage.objects (bucket_id, name, metadata) values
  ('documents', 'aaaaaaaa-0000-0000-0000-000000000002/kbis--1700000000000--kbis.pdf', '{"size": 1234, "mimetype": "application/pdf"}');
-- Chiffres du restaurateur, vus par lui-même (pour comparer)
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
set role authenticated;
select set_config('test.nina_analytics', public.my_merchant_analytics(30)::text, false);
select t.fails($$select public.team_merchants()$$, 'restaurants (équipe) : liste refusée à un restaurateur');
select t.fails($$select public.team_merchant('aaaaaaaa-0000-0000-0000-000000000002', 30)$$, 'restaurants (équipe) : fiche complète refusée à un restaurateur');
select t.ok((select count(*) = 1 from storage.objects where bucket_id = 'documents' and name like 'aaaaaaaa-0000-0000-0000-000000000002/%'), 'justificatifs : toujours visibles par leur restaurateur');
reset role;
select t.ok(current_setting('test.nina_analytics') <> '' and (current_setting('test.nina_analytics')::jsonb -> 'totals') is not null, 'restaurateur : ses statistiques toujours disponibles (même calcul pour l''équipe)');
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select t.fails($$select public.team_moderate_review('cccccccc-0000-0000-0000-000000000002', 'delete')$$, 'modération : refusée à une cliente');
select t.ok((select count(*) = 0 from storage.objects where bucket_id = 'documents'), 'justificatifs : invisibles pour une cliente');
reset role;
select set_config('request.jwt.claims', '{"sub":"66666666-6666-6666-6666-666666666666","role":"authenticated"}', false);
set role authenticated;
select t.ok((select bool_or(x ->> 'id' = 'aaaaaaaa-0000-0000-0000-000000000002' and (x -> 'docs' ->> 'kbis')::boolean and not (x -> 'docs' ->> 'hygiene')::boolean and (x ->> 'reported')::int = 2)
             from jsonb_array_elements(public.team_merchants()) x), 'restaurants (équipe) : liste avec justificatifs déposés et avis signalés');
select t.ok((select d -> 'analytics' = current_setting('test.nina_analytics')::jsonb and jsonb_array_length(d -> 'documents') = 1
                    and d -> 'owner' ? 'email' and d -> 'legal' ->> 'siret' = '98765432100019' and not (d ->> 'docs_ok')::boolean
             from (select public.team_merchant('aaaaaaaa-0000-0000-0000-000000000002', 30) d) x),
  'restaurants (équipe) : fiche complète, mêmes statistiques que le restaurateur, justificatifs, SIRET');
select t.ok((select count(*) = 1 from storage.objects where bucket_id = 'documents' and name like 'aaaaaaaa-0000-0000-0000-000000000002/kbis--%'), 'justificatifs : lisibles par l''équipe (pour les ouvrir)');
select t.fails($$select public.team_merchant('aaaaaaaa-0000-0000-0000-0000000000ff', 30)$$, 'restaurants (équipe) : fiche inconnue');
select public.team_moderate_review('cccccccc-0000-0000-0000-000000000001', 'keep');
select public.team_moderate_review('cccccccc-0000-0000-0000-000000000002', 'delete');
select t.fails($$select public.team_moderate_review('cccccccc-0000-0000-0000-000000000001', 'cacher')$$, 'modération : action inconnue refusée');
select t.fails($$select * from team_actions$$, 'journal de modération : illisible depuis le site');
reset role;
select t.ok((select reported_at is null from reviews where id = 'cccccccc-0000-0000-0000-000000000001'), 'modération : avis gardé, signalement levé');
select t.ok(not exists (select 1 from reviews where id = 'cccccccc-0000-0000-0000-000000000002'), 'modération : avis supprimé');
select t.ok((select count(*) = 2 and bool_and(user_id = '66666666-6666-6666-6666-666666666666') from team_actions), 'modération : chaque décision notée (qui, quoi, quel restaurant)');
delete from reviews where id = 'cccccccc-0000-0000-0000-000000000001';
delete from storage.objects where bucket_id = 'documents' and name like 'aaaaaaaa-0000-0000-0000-000000000002/%';
-- ===== Revenus (paiements Whop) =====
insert into billing_payments (id, merchant_id, membership_id, plan, period, amount_cents, refunded_cents, currency, paid_at) values
  ('pay_Test0001', 'aaaaaaaa-0000-0000-0000-000000000002', 'mem_Test0001', 'essentiel', 'month', 2900, 0, 'eur', now() - interval '1 hour'),
  ('pay_Test0002', 'aaaaaaaa-0000-0000-0000-000000000002', 'mem_Test0001', 'premium', 'month', 7900, 7900, 'eur', now() - interval '2 hours'),
  ('pay_Test0003', null, null, null, null, 5000, 0, 'usd', now() - interval '3 hours'),
  ('pay_Test0004', null, null, 'essentiel', 'year', 29000, 0, 'eur', now() - interval '400 days');
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select t.fails($$select public.team_revenue()$$, 'revenus : refusés à une cliente');
select t.fails($$select * from billing_payments$$, 'paiements : illisibles depuis le site');
select t.fails($$insert into billing_payments (id, amount_cents, currency, paid_at) values ('pay_Pirate01', 1, 'eur', now())$$, 'paiements : aucune écriture depuis le site');
reset role;
select set_config('request.jwt.claims', '{"sub":"66666666-6666-6666-6666-666666666666","role":"authenticated"}', false);
set role authenticated;
select t.ok((select (r -> 'collected' ->> 'last_7d')::int = 2900 and (r -> 'collected' ->> 'all_time')::int = 31900
                    and (r -> 'collected' ->> 'refunds_this_month')::int >= 7900 and (r ->> 'other_currencies')::int = 1
                    and jsonb_array_length(r -> 'daily') = 30 and jsonb_array_length(r -> 'monthly') = 12
                    and (r -> 'setup' ->> 'payments')::int = 4 and jsonb_array_length(r -> 'prices') = 5
             from (select public.team_revenue() r) x), 'revenus : encaissé (remboursements déduits, euros seulement), par jour et par mois, pour l''équipe');
reset role;
delete from billing_payments;
delete from team_admins where user_id = '66666666-6666-6666-6666-666666666666';
delete from client_errors;
select set_config('request.jwt.claims', '', false);

-- ===== QR code de visite (usage unique, validé par le restaurateur) =====
set session_replication_role = replica;   -- mise en place directe : fiche de Sam en ligne, offre de Nina
update merchants set status = 'published', is_open = true where id = 'aaaaaaaa-0000-0000-0000-000000000005';
insert into promotions (id, merchant_id, kind, title, created_at, ends_at) values
  ('bbbbbbbb-0000-0000-0000-00000000000a', 'aaaaaaaa-0000-0000-0000-000000000002', 'other', 'Offre de Nina', now(), now() + interval '1 day'),
  ('bbbbbbbb-0000-0000-0000-00000000000b', 'aaaaaaaa-0000-0000-0000-000000000005', 'other', 'Offre finie', now() - interval '2 hours', now() - interval '1 hour');
set session_replication_role = origin;
select set_config('test.promo', (select id::text from promotions where title = 'Offre du mois'), false);
select t.ok((select count(distinct x) = 2000 and bool_and(x ~ '^[0-9A-HJKMNP-TV-Z]{10}$') from (select private.new_visit_token() x from generate_series(1, 2000)) g),
  'QR : jetons de 10 caractères tirés au hasard, tous différents (2 000 tirages)');
select t.ok(private.normalize_visit_token(' k7p4-qx9m-2t ') = 'K7P4QX9M2T' and private.normalize_visit_token('OIL') = '011', 'QR : code tapé à la main normalisé (minuscules, tirets, O/I/L)');

select set_config('request.jwt.claims', '', false);
set role anon;
select t.fails($$select * from public.issue_visit_pass('aaaaaaaa-0000-0000-0000-000000000005')$$, 'QR : visiteur sans compte, aucun QR code');
select t.fails($$select public.redeem_visit_pass('K7P4QX9M2T')$$, 'QR : visiteur sans compte, aucun scan');
select t.fails($$select public.merchant_visit_summary()$$, 'QR : visiteur sans compte, aucun total');
reset role;

-- Léa (cliente)
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select set_config('test.tok1', (select token from public.issue_visit_pass('aaaaaaaa-0000-0000-0000-000000000005')), false);
select t.ok(current_setting('test.tok1') ~ '^[0-9A-HJKMNP-TV-Z]{10}$', 'QR : la cliente obtient un QR code pour un restaurant en ligne');
select t.ok((select expires_at between now() + interval '70 seconds' and now() + interval '80 seconds' and promo_title is null
  from public.issue_visit_pass('aaaaaaaa-0000-0000-0000-000000000005')), 'QR : valable 75 secondes');
select t.fails($$select * from public.issue_visit_pass('aaaaaaaa-0000-0000-0000-000000000002')$$, 'QR : refusé pour un restaurant pas en ligne (brouillon)');
select t.fails($$select * from public.issue_visit_pass('aaaaaaaa-0000-0000-0000-000000000005', 'bbbbbbbb-0000-0000-0000-00000000000a')$$, 'QR : refusé avec l''offre d''un autre restaurant');
select t.fails($$select * from public.issue_visit_pass('aaaaaaaa-0000-0000-0000-000000000005', 'bbbbbbbb-0000-0000-0000-00000000000b')$$, 'QR : refusé avec une offre terminée');
select t.fails($$select * from public.visit_passes$$, 'QR : la cliente ne peut pas lire la table des QR codes');
select t.fails($$insert into public.visits (merchant_id, user_id) values ('aaaaaaaa-0000-0000-0000-000000000005', '33333333-3333-3333-3333-333333333333')$$, 'QR : la cliente ne peut pas s''inventer une visite');
select t.fails($$select public.redeem_visit_pass(current_setting('test.tok1'))$$, 'QR : la cliente ne peut pas valider elle-même son QR code');
reset role;
select t.ok((select expires_at <= now() + interval '10 seconds' from visit_passes where token = current_setting('test.tok1')), 'QR : l''ancien QR expire 10 secondes après le nouveau');
select t.ok((select count(*) = 1 from visit_passes where user_id = '33333333-3333-3333-3333-333333333333' and expires_at > now() + interval '30 seconds'), 'QR : un seul QR pleinement valable à la fois par client et restaurant');
select set_config('test.tok1', (select token from visit_passes where user_id = '33333333-3333-3333-3333-333333333333' order by created_at desc, expires_at desc limit 1), false);

-- Sam (restaurateur, sans compte client) ne peut pas tirer de QR ; Nina ne peut pas valider celui de Sam
select set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555","role":"authenticated"}', false);
set role authenticated;
select t.fails($$select * from public.issue_visit_pass('aaaaaaaa-0000-0000-0000-000000000005')$$, 'QR : réservé aux comptes clients (refusé au restaurateur)');
reset role;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
set role authenticated;
select t.ok((public.redeem_visit_pass(current_setting('test.tok1')) ->> 'status') = 'other_restaurant', 'QR : refusé par un autre restaurateur (« QR d''un autre restaurant »)');
reset role;
select t.ok((select used_at is null from visit_passes where token = current_setting('test.tok1')), 'QR : toujours utilisable après la tentative d''un autre restaurateur');

-- Sam valide
select set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555","role":"authenticated"}', false);
set role authenticated;
select set_config('test.r', public.redeem_visit_pass(lower(substr(current_setting('test.tok1'), 1, 4) || '-' || substr(current_setting('test.tok1'), 5)))::text, false);
select t.ok((current_setting('test.r')::jsonb ->> 'status') = 'ok' and (current_setting('test.r')::jsonb ->> 'visit_number') = '1'
  and not (current_setting('test.r')::jsonb ? 'user_id') and current_setting('test.r') !~* 'Léa|3333',
  'QR : le restaurateur valide (code tapé en minuscules avec tiret) : 1re visite, aucun nom ni identifiant');
select t.ok((public.redeem_visit_pass(current_setting('test.tok1')) ->> 'status') = 'used', 'QR : usage unique (deuxième scan refusé)');
select t.ok((public.redeem_visit_pass('ZZZZZZZZZZ') ->> 'status') = 'unknown' and (public.redeem_visit_pass('<script>') ->> 'status') = 'unknown'
  and (public.redeem_visit_pass(null) ->> 'status') = 'unknown', 'QR : code inconnu ou invalide refusé proprement');
select t.ok((select count(*) = 0 from public.visits), 'QR : le restaurateur ne voit aucune visite une par une');
select t.fails($$select * from public.visit_passes$$, 'QR : le restaurateur ne peut pas lire la table des QR codes');
reset role;

-- Léa voit que son QR a été validé, puis utilise l'offre
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select t.ok((public.visit_pass_status(current_setting('test.tok1')) ->> 'status') = 'ok' and (public.visit_pass_status(current_setting('test.tok1')) ->> 'visit_number') = '1',
  'QR : la cliente voit « Validé ! » (1re visite)');
select set_config('test.tok2', (select token from public.issue_visit_pass('aaaaaaaa-0000-0000-0000-000000000005', current_setting('test.promo')::uuid)), false);
select t.ok((public.visit_pass_status(current_setting('test.tok2')) ->> 'status') = 'pending', 'QR : en attente du scan');
select t.ok((select count(*) = 1 from public.visits), 'QR : la cliente voit sa visite');
reset role;
select set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555","role":"authenticated"}', false);
set role authenticated;
select set_config('test.r', public.redeem_visit_pass(current_setting('test.tok2'))::text, false);
select t.ok((current_setting('test.r')::jsonb ->> 'status') = 'ok' and (current_setting('test.r')::jsonb ->> 'promo_title') = 'Offre du mois'
  and (current_setting('test.r')::jsonb ->> 'visit_number') = '2' and (current_setting('test.r')::jsonb ->> 'promo_used_today') = 'false',
  'QR avec offre : le restaurateur voit l''offre à appliquer (2e visite)');
reset role;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select set_config('test.tok3', (select token from public.issue_visit_pass('aaaaaaaa-0000-0000-0000-000000000005', current_setting('test.promo')::uuid)), false);
reset role;
select set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555","role":"authenticated"}', false);
set role authenticated;
select t.ok((public.redeem_visit_pass(current_setting('test.tok3')) ->> 'status') = 'duplicate', 'QR : même client et même offre validés il y a moins de 20 min : pas compté deux fois');
reset role;
update visits set visited_at = visited_at - interval '21 minutes';   -- 21 minutes plus tard…
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select set_config('test.tok4', (select token from public.issue_visit_pass('aaaaaaaa-0000-0000-0000-000000000005', current_setting('test.promo')::uuid)), false);
select set_config('test.tok5', (select token from public.issue_visit_pass('aaaaaaaa-0000-0000-0000-000000000005')), false);
reset role;
update visit_passes set created_at = now() - interval '2 minutes', expires_at = now() - interval '1 minute' where token = current_setting('test.tok5');
select set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555","role":"authenticated"}', false);
set role authenticated;
select t.ok((public.redeem_visit_pass(current_setting('test.tok4')) ->> 'promo_used_today') = 'true', 'QR : le restaurateur est prévenu si l''offre a déjà servi aujourd''hui à ce client');
select t.ok((public.redeem_visit_pass(current_setting('test.tok5')) ->> 'status') = 'expired', 'QR : QR expiré refusé');
select t.ok((select (s ->> 'today')::int = 3 and (s ->> 'today_offers')::int = 2 and (s ->> 'clients_30d')::int = 1 and (s ->> 'returning_30d')::int = 1
  from public.merchant_visit_summary() s), 'QR : le restaurateur voit ses totaux (3 visites aujourd''hui, 2 offres, 1 client fidèle)');
reset role;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select t.ok(public.merchant_visit_summary() is null, 'QR : une cliente n''a aucun total de restaurant');
select t.ok((select count(*) = 3 from public.visits), 'QR : la cliente voit ses 3 visites');
reset role;
select set_config('request.jwt.claims', '{"sub":"66666666-6666-6666-6666-666666666666","role":"authenticated"}', false);
set role authenticated;
select t.ok((select count(*) = 0 from public.visits), 'QR : une autre cliente ne voit pas les visites de Léa');
select t.ok((public.visit_pass_status(current_setting('test.tok2')) ->> 'status') = 'unknown', 'QR : une autre cliente ne peut pas suivre le QR de Léa');
reset role;
insert into visit_passes (token, user_id, merchant_id, expires_at)
  select private.new_visit_token(), '66666666-6666-6666-6666-666666666666', 'aaaaaaaa-0000-0000-0000-000000000005', now() + interval '1 minute' from generate_series(1, 120);
set role authenticated;
select t.fails($$select * from public.issue_visit_pass('aaaaaaaa-0000-0000-0000-000000000005')$$, 'QR : plafond de 120 QR codes par heure et par client');
reset role;
select set_config('request.jwt.claims', '', false);
select t.ok(not has_table_privilege('anon', 'public.visit_passes', 'select') and not has_table_privilege('authenticated', 'public.visit_passes', 'select')
  and not has_table_privilege('authenticated', 'public.visits', 'insert') and not has_table_privilege('authenticated', 'public.visits', 'update')
  and not has_table_privilege('authenticated', 'public.visits', 'delete') and not has_table_privilege('anon', 'public.visits', 'select'),
  'QR : droits minimaux sur les tables (aucune écriture directe)');

-- ===== Sauvegarde automatique : rôle en lecture seule =====
select t.ok((select rolcanlogin and rolbypassrls and not rolsuper and not rolcreaterole and not rolcreatedb and not rolreplication and rolconnlimit = 3
  from pg_roles where rolname = 'flashmiam_sauvegarde'), 'sauvegarde : rôle de lecture sans aucun pouvoir d''administration, 3 connexions au plus');
select t.ok(pg_has_role('flashmiam_sauvegarde', 'pg_read_all_data', 'USAGE'), 'sauvegarde : lecture de toutes les données');
select t.ok(not pg_has_role('flashmiam_sauvegarde', 'anon', 'MEMBER') and not pg_has_role('flashmiam_sauvegarde', 'authenticated', 'MEMBER')
  and not pg_has_role('flashmiam_sauvegarde', 'service_role', 'MEMBER'), 'sauvegarde : aucun des droits de l''API');
select t.ok(not exists (select 1 from pg_auth_members m join pg_roles r on r.oid = m.member
  where m.roleid = 'flashmiam_sauvegarde'::regrole and r.rolname not in ('postgres', 'supabase_admin')), 'sauvegarde : aucun autre rôle (ni l''API) ne peut l''emprunter');
select t.ok(exists (select 1 from pg_db_role_setting s where s.setrole = 'flashmiam_sauvegarde'::regrole
  and 'default_transaction_read_only=on' = any(s.setconfig)), 'sauvegarde : transactions en lecture seule par défaut');
select t.ok(not exists (select 1 from pg_proc p where p.prosecdef and has_function_privilege('flashmiam_sauvegarde', p.oid, 'execute')
  and p.pronamespace not in ('pg_catalog'::regnamespace, 'information_schema'::regnamespace)), 'sauvegarde : aucune fonction à droits élevés appelable (pas d''écriture détournée)');
select set_config('test.nb', (select count(*) from merchants)::text || '/' || (select count(*) from profiles)::text || '/' || (select count(*) from auth.users)::text, false);
set role flashmiam_sauvegarde;
select t.ok((select count(*) from public.merchants)::text || '/' || (select count(*) from public.profiles)::text || '/' || (select count(*) from auth.users)::text
  = current_setting('test.nb'), 'sauvegarde : voit TOUTES les lignes (fiches, profils, comptes), règles RLS contournées pour une copie complète');
select t.ok((select count(*) = 1 from private.app_secrets where name = 'purge_token') and (select count(*) >= 0 from storage.objects), 'sauvegarde : lit aussi les réglages privés et la liste des fichiers');
select t.fails($$insert into public.team_admins (user_id) values ('11111111-1111-1111-1111-111111111111')$$, 'sauvegarde : ajout refusé (membre de l''équipe)');
select t.fails($$update public.merchants set name = 'Piraté'$$, 'sauvegarde : modification refusée (fiches)');
select t.fails($$delete from public.profiles$$, 'sauvegarde : suppression refusée (profils)');
select t.fails($$truncate public.site_events$$, 'sauvegarde : vidage d''une table refusé');
select t.fails($$update auth.users set email = 'pirate@exemple.fr'$$, 'sauvegarde : comptes non modifiables');
select t.fails($$create table public.porte_derobee (i int)$$, 'sauvegarde : création de table refusée');
select t.fails($$select private.rotate_backup_password()$$, 'sauvegarde : ne peut pas changer son propre mot de passe');
reset role;
set role service_role;
select t.fails($$select private.rotate_backup_password()$$, 'mot de passe de la sauvegarde : impossible à changer par le serveur (clé service_role)');
reset role;
set role authenticated;
select t.fails($$select private.rotate_backup_password()$$, 'mot de passe de la sauvegarde : impossible à changer par une personne connectée');
reset role;
select set_config('test.mdp1', private.rotate_backup_password(), false);
select t.ok(current_setting('test.mdp1') ~ '^[0-9a-f]{64}$' and private.rotate_backup_password() <> current_setting('test.mdp1')
  and (select rolpassword like 'SCRAM-SHA-256$%' from pg_authid where rolname = 'flashmiam_sauvegarde'),
  'mot de passe de la sauvegarde : 64 caractères tirés au hasard, différent à chaque fois, conservé haché (SCRAM)');
select set_config('test.mdp1', '', false);

-- Équipiers : l'adresse invitée n'est lisible que par le restaurateur qui l'a saisie (et la personne invitée)
reset role;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
set role authenticated;
insert into merchant_staff (merchant_id, email) values ('aaaaaaaa-0000-0000-0000-000000000002', 'equipier@exemple.fr');
select t.ok((select count(*) = 1 from merchant_staff where email = 'equipier@exemple.fr'), 'équipiers : le restaurateur voit l''adresse qu''il a invitée');
reset role;
select set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555","role":"authenticated"}', false);
set role authenticated;
select t.ok((select count(*) = 0 from merchant_staff), 'équipiers : un autre restaurateur ne voit aucune adresse invitée');
select t.fails($$insert into merchant_staff (merchant_id, email) values ('aaaaaaaa-0000-0000-0000-000000000002', 'intrus@exemple.fr')$$, 'équipiers : impossible d''inviter dans le restaurant d''un autre');
reset role;
set role anon;
select t.fails($$select * from merchant_staff$$, 'équipiers : illisible pour un visiteur');
reset role;
select set_config('request.jwt.claims', '', false);

-- ===== Carte de fidélité v2 : option payante, réglages libres, paliers, points, relances =====
reset role;
select set_config('request.jwt.claims', '', false);
insert into merchant_subscriptions (merchant_id, mode, status, plan, period) values ('aaaaaaaa-0000-0000-0000-000000000005', 'demo', 'active', 'essentiel', 'month')
  on conflict (merchant_id) do update set status = 'active';
delete from visits where merchant_id = 'aaaaaaaa-0000-0000-0000-000000000005';
set session_replication_role = replica;   -- fiche de Sam complète (mise en place directe)
insert into storage.objects (bucket_id, name) values ('documents', 'aaaaaaaa-0000-0000-0000-000000000005/kbis--9--k.pdf'), ('documents', 'aaaaaaaa-0000-0000-0000-000000000005/hygiene--9--h.pdf');
update merchants set description = 'Burgers du marché, frites maison et sauces du jour.', address = '1 Place Napoléon 85000 La Roche-sur-Yon',
  lat = 46.6706, lng = -1.4268, photos_urls = '{https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/photos/aaaaaaaa-0000-0000-0000-000000000005/a.jpg}',
  opening_hours = '{"services":[["11:30","14:30"]],"closed_on":[]}', status = 'published', is_open = true, approved_at = now() where id = 'aaaaaaaa-0000-0000-0000-000000000005';
set session_replication_role = origin;
select set_config('test.card', '{"name":"Club Burger","unit":"visit","rewards":[{"at":3,"label":"Une boisson offerte"},{"at":5,"label":"Un menu offert"}],"welcome":1,"color":"tomato","icon":"🍔","terms":"Hors boissons alcoolisées","mail":{"near":[1],"delay":0,"reward":true,"back_days":30,"note":"À bientôt !"}}', false);

-- Sam (restaurateur)
select set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555","role":"authenticated"}', false);
set role authenticated;
select t.fails($$update merchants set loyalty_card = '{"name":"X","unit":"visit","rewards":[{"at":5,"label":"Menu"}]}' where id = 'aaaaaaaa-0000-0000-0000-000000000005'$$, 'fidélité : carte refusée (nom ou récompense trop courts)');
select t.fails($$update merchants set loyalty_card = '{"name":"Club","unit":"visit","rewards":[{"at":5,"label":"Un menu"},{"at":3,"label":"Une boisson"}]}' where id = 'aaaaaaaa-0000-0000-0000-000000000005'$$, 'fidélité : paliers dans le désordre refusés');
select t.fails($$update merchants set loyalty_card = '{"name":"Club","unit":"visit","rewards":[{"at":5,"label":"Un menu"}],"pirate":1}' where id = 'aaaaaaaa-0000-0000-0000-000000000005'$$, 'fidélité : réglage inconnu refusé');
select t.fails($$update merchants set loyalty_card = '{"name":"Club","unit":"visit","rewards":[{"at":5,"label":"Un menu"}],"icon":"<b>"}' where id = 'aaaaaaaa-0000-0000-0000-000000000005'$$, 'fidélité : icône hors liste refusée');
select t.fails($$update merchants set loyalty_card = '{"name":"Club","unit":"visit","rewards":[{"at":5,"label":"Un menu"}],"mail":{"near":[5]}}' where id = 'aaaaaaaa-0000-0000-0000-000000000005'$$, 'fidélité : relance « plus que 5 » refusée sur une carte de 5 visites');
select t.fails($$update merchants set loyalty_card = '{"name":"Club","unit":"visit","rewards":[{"at":51,"label":"Un menu"}]}' where id = 'aaaaaaaa-0000-0000-0000-000000000005'$$, 'fidélité : plus de 50 tampons refusé');
select t.fails($$update merchants set loyalty_card = '{"name":"Club","unit":"point","per_visit":0,"per_euro":0,"rewards":[{"at":100,"label":"Un menu"}]}' where id = 'aaaaaaaa-0000-0000-0000-000000000005'$$, 'fidélité : carte à points qui ne donne aucun point refusée');
select t.ok(t.affected(format($$update merchants set loyalty_card = %L where id = 'aaaaaaaa-0000-0000-0000-000000000005'$$, current_setting('test.card'))) = 1, 'fidélité : le restaurateur règle sa carte (paliers, bienvenue, relances)');
select t.ok((select not loyalty_active from merchants where id = 'aaaaaaaa-0000-0000-0000-000000000005'), 'fidélité : carte pas en service sans l''option payante');
select t.fails($$update merchants set loyalty_active = true where id = 'aaaaaaaa-0000-0000-0000-000000000005'$$, 'fidélité : le restaurateur ne peut pas mettre sa carte en service lui-même');
select t.fails($$insert into merchant_addons (merchant_id, addon, mode) values ('aaaaaaaa-0000-0000-0000-000000000005', 'loyalty', 'whop')$$, 'option : impossible de se déclarer payé sur Whop');
select t.fails($$insert into merchant_addons (merchant_id, addon) values ('aaaaaaaa-0000-0000-0000-000000000002', 'loyalty')$$, 'option : impossible de l''activer sur la fiche d''un autre');
select t.ok(t.affected($$insert into merchant_addons (merchant_id, addon) values ('aaaaaaaa-0000-0000-0000-000000000005', 'loyalty')$$) = 1, 'option : activée en démonstration (paiement Whop fermé)');
select t.ok((select loyalty_active from merchants where id = 'aaaaaaaa-0000-0000-0000-000000000005'), 'fidélité : carte en service dès l''option activée');
select t.fails($$select * from loyalty_mails$$, 'fidélité : le restaurateur ne lit pas la file des relances');
reset role;
set role anon;
select t.ok((select loyalty_active and loyalty_card ->> 'name' = 'Club Burger' from merchants where id = 'aaaaaaaa-0000-0000-0000-000000000005'), 'fidélité : règles de la carte visibles par tous sur la fiche');
select t.fails($$select * from merchant_addons$$, 'option : illisible pour un visiteur');
select t.fails($$select public.my_loyalty('aaaaaaaa-0000-0000-0000-000000000005')$$, 'fidélité : visiteur sans compte, pas de carte personnelle');
reset role;

-- Léa (cliente) : carte vide, puis visites validées par Sam
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select t.ok((select (x ->> 'member')::boolean = false and (x ->> 'balance')::int = 0 and (x -> 'next' ->> 'at')::int = 3 and x ->> 'name' = 'Club Burger'
  from (select public.my_loyalty('aaaaaaaa-0000-0000-0000-000000000005') x) q), 'fidélité : la cliente voit la carte, vide, et le premier palier');
select t.fails($$insert into loyalty_members (merchant_id, user_id, balance) values ('aaaaaaaa-0000-0000-0000-000000000005', '33333333-3333-3333-3333-333333333333', 99)$$, 'fidélité : la cliente ne peut pas s''ajouter des tampons');
select t.fails($$select public.claim_loyalty_mails()$$, 'fidélité : la file des relances est réservée au serveur');
select t.fails($$select public.my_loyalty_stats()$$, 'fidélité : statistiques réservées aux restaurateurs');
select set_config('test.lt1', (select token from public.issue_visit_pass('aaaaaaaa-0000-0000-0000-000000000005')), false);
reset role;
select set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555","role":"authenticated"}', false);
set role authenticated;
select set_config('test.r', (public.redeem_visit_pass(current_setting('test.lt1')) -> 'loyalty')::text, false);
select t.ok((select (x ->> 'balance')::int = 2 and (x ->> 'welcome')::int = 1 and (x -> 'next' ->> 'remaining')::int = 1 and jsonb_array_length(x -> 'earned') = 0
  from (select current_setting('test.r')::jsonb x) q), '1re visite : 1 tampon + 1 de bienvenue, plus qu''1 avant la boisson');
reset role;
select t.ok((select count(*) = 1 from loyalty_mails where kind = 'near' and remaining = 1 and status = 'pending'), 'relance « plus qu''1 visite » mise en file');
update visits set visited_at = visited_at - interval '1 day' where merchant_id = 'aaaaaaaa-0000-0000-0000-000000000005';
update loyalty_members set last_visit_at = last_visit_at - interval '1 day' where merchant_id = 'aaaaaaaa-0000-0000-0000-000000000005';

select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select set_config('test.lt2', (select token from public.issue_visit_pass('aaaaaaaa-0000-0000-0000-000000000005')), false);
reset role;
select set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555","role":"authenticated"}', false);
set role authenticated;
select set_config('test.r', (public.redeem_visit_pass(current_setting('test.lt2')) -> 'loyalty')::text, false);
select t.ok((select (x ->> 'balance')::int = 3 and x -> 'earned' = '["Une boisson offerte"]' and jsonb_array_length(x -> 'available') = 1 and (x -> 'next' ->> 'at')::int = 5
  from (select current_setting('test.r')::jsonb x) q), '2e visite : palier 1 atteint (boisson offerte), prochain palier à 5');
reset role;
select t.ok((select count(*) = 1 from loyalty_mails where kind = 'reward' and status = 'pending') and (select count(*) = 1 from loyalty_mails where kind = 'near' and status = 'skipped'),
  'relance « récompense gagnée » en file ; « plus qu''1 » annulée (la cliente est revenue)');
select t.ok((select visits = 2 and balance = 3 and rewards_earned = 1 from loyalty_members where user_id = '33333333-3333-3333-3333-333333333333'), 'compteur de la cliente tenu par la base');

-- Récompense remise en caisse ; une visite par jour au plus
select set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555","role":"authenticated"}', false);
set role authenticated;
select t.ok((select x ->> 'status' = 'ok' and x ->> 'label' = 'Une boisson offerte' and (x ->> 'remaining')::int = 0
  from (select public.use_loyalty_reward(current_setting('test.lt2')) x) q), 'récompense remise en caisse et notée');
select t.ok((public.use_loyalty_reward(current_setting('test.lt2')) ->> 'status') = 'none', 'récompense : pas deux fois');
update merchants set loyalty_card = loyalty_card || '{"daily_limit":true}' where id = 'aaaaaaaa-0000-0000-0000-000000000005';
reset role;
update visits set visited_at = visited_at - interval '1 hour' where merchant_id = 'aaaaaaaa-0000-0000-0000-000000000005';
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select set_config('test.lt3', (select token from public.issue_visit_pass('aaaaaaaa-0000-0000-0000-000000000005')), false);
reset role;
select set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555","role":"authenticated"}', false);
set role authenticated;
select t.ok((select (x ->> 'limited')::boolean and (x ->> 'balance')::int = 3 from (select public.redeem_visit_pass(current_setting('test.lt3')) -> 'loyalty' x) q),
  '« 1 tampon par jour » : 2e passage du jour validé, sans tampon');
select t.ok((select (x ->> 'members')::int = 1 and (x ->> 'rewards_used')::int = 1 and (x ->> 'rewards_earned')::int = 1 from (select public.my_loyalty_stats() x) q),
  'statistiques du restaurateur : totaux seulement');
select t.ok((select count(*) = 0 from loyalty_members), 'le restaurateur ne voit pas la carte de ses clients une par une');
-- Passage aux points (2 points par euro) : compteurs remis à zéro, montant saisi en caisse une seule fois
update merchants set loyalty_card = '{"name":"Club Burger","unit":"point","per_visit":0,"per_euro":2,"rewards":[{"at":100,"label":"Un dessert"},{"at":200,"label":"Un menu offert"}]}'
  where id = 'aaaaaaaa-0000-0000-0000-000000000005';
select t.ok((select (public.loyalty_add_purchase(current_setting('test.lt3'), 2550) ->> 'balance')::int = 51), 'points : 25,50 € × 2 points = 51 points (compteur reparti de zéro)');
select t.fails($$select public.loyalty_add_purchase(current_setting('test.lt3'), 1000)$$, 'points : montant d''un passage enregistré une seule fois');
select t.fails($$select public.loyalty_add_purchase(current_setting('test.lt3'), 200000)$$, 'points : montant au-delà de 1 000 € refusé');
reset role;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select t.fails($$select public.loyalty_add_purchase(current_setting('test.lt3'), 5000)$$, 'points : la cliente ne peut pas déclarer un achat');
select t.ok((select (x ->> 'balance')::int = 51 and x ->> 'unit' = 'point' and jsonb_array_length(x -> 'history') >= 3
  from (select public.my_loyalty('aaaaaaaa-0000-0000-0000-000000000005') x) q), 'la cliente voit ses points et son historique');
select t.ok((select jsonb_array_length(x) = 1 and x -> 0 ->> 'merchant_name' = 'Chez Sam' from (select public.my_loyalty_cards() x) q), '« Mes cartes de fidélité » : la carte de la cliente');
select t.ok(public.set_loyalty_mails('aaaaaaaa-0000-0000-0000-000000000005', false) = false, 'la cliente refuse les relances de ce restaurant');
select set_config('test.unsub', (select email_token::text from profiles where id = '33333333-3333-3333-3333-333333333333'), false);
select t.ok((select count(*) = 0 from loyalty_rewards where user_id <> '33333333-3333-3333-3333-333333333333'), 'récompenses : la cliente ne voit que les siennes');
reset role;

-- Envoi des relances : notification dans l'appli, e-mail seulement si accepté ; lien de désinscription
insert into loyalty_mails (merchant_id, user_id, kind, remaining, reward, created_at) values
  ('aaaaaaaa-0000-0000-0000-000000000005', '33333333-3333-3333-3333-333333333333', 'back', 49, 'Un dessert', now() + interval '1 second');
set role service_role;
select t.ok(jsonb_array_length(public.claim_loyalty_mails(50, false)) = 0, 'relances : rien en e-mail quand le client les a refusées pour ce restaurant');
reset role;
select t.ok((select count(*) >= 1 from notifications where kind = 'loyalty' and user_id = '33333333-3333-3333-3333-333333333333'), 'relances : notification dans l''appli quand même');
update loyalty_members set mails = true where user_id = '33333333-3333-3333-3333-333333333333';
insert into loyalty_mails (merchant_id, user_id, kind, remaining, reward, created_at) values
  ('aaaaaaaa-0000-0000-0000-000000000005', '33333333-3333-3333-3333-333333333333', 'back', 49, 'Un dessert', now() + interval '1 second');
set role service_role;
select set_config('test.claim', public.claim_loyalty_mails(50, false)::text, false);
select t.ok((select jsonb_array_length(x) = 1 and x -> 0 ->> 'email' = 'lea@etu.fr' and x -> 0 ->> 'unsubscribe' = current_setting('test.unsub')
  from (select current_setting('test.claim')::jsonb x) q), 'relances : e-mail prêt (adresse, carte, lien de désinscription)');
select public.finish_loyalty_mail((current_setting('test.claim')::jsonb -> 0 ->> 'id')::uuid, true);
reset role;
select t.ok((select status = 'sent' and note is null from loyalty_mails where id = (current_setting('test.claim')::jsonb -> 0 ->> 'id')::uuid), 'relances : marquée envoyée');
set role anon;
select t.ok(public.loyalty_unsubscribe(current_setting('test.unsub')::uuid), 'lien « Ne plus recevoir ces e-mails » : sans connexion');
select t.ok(not public.loyalty_unsubscribe(gen_random_uuid()), 'lien de désinscription : jeton inconnu sans effet');
reset role;
select t.ok((select not loyalty_emails from profiles where id = '33333333-3333-3333-3333-333333333333'), 'désinscription enregistrée');

-- Option arrêtée : la carte n'est plus en service
select set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555","role":"authenticated"}', false);
set role authenticated;
select t.ok(t.affected($$delete from merchant_addons where merchant_id = 'aaaaaaaa-0000-0000-0000-000000000005'$$) = 1, 'option de démonstration arrêtée par le restaurateur');
select t.ok((select not loyalty_active from merchants where id = 'aaaaaaaa-0000-0000-0000-000000000005'), 'fidélité : carte arrêtée avec l''option');
reset role;
-- Carte arrêtée : plus de points, mais la récompense déjà gagnée reste à remettre en caisse
insert into loyalty_rewards (merchant_id, user_id, reward, expires_at) values
  ('aaaaaaaa-0000-0000-0000-000000000005', '33333333-3333-3333-3333-333333333333', 'Un dessert', now() + interval '30 days');
update visits set visited_at = visited_at - interval '1 hour' where merchant_id = 'aaaaaaaa-0000-0000-0000-000000000005';
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select set_config('test.lt4', (select token from public.issue_visit_pass('aaaaaaaa-0000-0000-0000-000000000005')), false);
reset role;
select set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555","role":"authenticated"}', false);
set role authenticated;
select t.ok((select (x ->> 'paused')::boolean and (x ->> 'gained')::int = 0 and x -> 'available' -> 0 ->> 'label' = 'Un dessert'
  from (select public.redeem_visit_pass(current_setting('test.lt4')) -> 'loyalty' x) q), 'carte arrêtée : la récompense déjà gagnée s''affiche au scanner');
select t.ok((public.use_loyalty_reward(current_setting('test.lt4')) ->> 'status') = 'ok', 'carte arrêtée : la récompense déjà gagnée est remise');
reset role;
select t.ok((select balance = 51 from loyalty_members where user_id = '33333333-3333-3333-3333-333333333333'), 'carte arrêtée : aucun point ajouté');
select set_config('request.jwt.claims', '', false);

-- ===== Notifications personnalisées des restaurateurs (messages) =====
reset role;
select set_config('request.jwt.claims', '', false);
update loyalty_members set mails = true where merchant_id = 'aaaaaaaa-0000-0000-0000-000000000005';
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select t.fails($$select public.send_merchant_message(null, 'Coucou', null, 'all', 'fiche')$$, 'messages : un client ne peut pas en envoyer');
select t.fails($$select public.message_audience()$$, 'messages : totaux réservés aux restaurateurs');
select t.fails($$insert into merchant_messages (merchant_id, body, audience, send_at) values ('aaaaaaaa-0000-0000-0000-000000000005', 'Spam', 'all', now())$$, 'messages : écriture directe impossible');
reset role;
select set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555","role":"authenticated"}', false);
set role authenticated;
select t.ok((select (x ->> 'loyalty')::int >= 1 and (x ->> 'all')::int >= (x ->> 'loyalty')::int and (x ->> 'week_used')::int = 0
  from (select public.message_audience() x) q), 'messages : le restaurateur voit combien de clients le recevraient (totaux)');
select t.fails($$select public.send_merchant_message(null, 'Commandez sur https://pirate.example', null, 'all', 'fiche')$$, 'messages : lien refusé');
select t.fails($$select public.send_merchant_message(null, 'Coucou', '<b>', 'all', 'fiche')$$, 'messages : icône hors liste refusée');
select t.fails($$select public.send_merchant_message(null, repeat('a', 141), null, 'all', 'fiche')$$, 'messages : plus de 140 caractères refusé');
select t.fails($$select public.send_merchant_message(repeat('a', 41), 'Coucou', null, 'all', 'fiche')$$, 'messages : titre de plus de 40 caractères refusé');
select t.fails($$select public.send_merchant_message(null, '   ', null, 'all', 'fiche')$$, 'messages : message vide refusé');
select t.fails($$select public.send_merchant_message(null, 'Coucou', null, 'tout le monde', 'fiche')$$, 'messages : destinataires inconnus refusés');
select t.fails($$select public.send_merchant_message(null, 'Coucou', null, 'all', 'loyalty')$$, 'messages : page « fidélité » refusée quand la carte n''est pas en service');
select t.fails($$select public.send_merchant_message(null, 'Coucou', null, 'all', 'fiche', now() + interval '20 days')$$, 'messages : envoi au-delà de 14 jours refusé');
select set_config('test.msg', public.send_merchant_message('Menu du jour', 'Burger   maison + frites à 9,90 €', '🍔', 'all', 'menu')::text, false);
select t.ok((select x ->> 'status' = 'sent' and (x ->> 'recipients')::int >= 1 from (select current_setting('test.msg')::jsonb x) q), 'messages : envoyé tout de suite aux clients');
select t.fails($$select public.send_merchant_message(null, 'Encore moi', null, 'all', 'fiche')$$, 'messages : une notification par jour au plus');
select t.ok((select count(*) = 1 from merchant_messages), 'messages : le restaurateur voit les siens');
reset role;
select t.ok((select count(*) = 1 and bool_and(title = '🍔 Chez Sam' and body = E'Menu du jour\nBurger maison + frites à 9,90 €' and tab = 'menu' and ref_id = (current_setting('test.msg')::jsonb ->> 'id')::uuid)
  from notifications where kind = 'message' and user_id = '33333333-3333-3333-3333-333333333333'), 'messages : notification de la cliente (icône, nom du restaurant, titre, texte, page)');
-- Semaine suivante : 3 messages au plus (lundi, mardi, mercredi), un par jour
select set_config('test.mon', ((date_trunc('week', now() at time zone 'Europe/Paris') + interval '7 days 10 hours') at time zone 'Europe/Paris')::text, false);
select set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555","role":"authenticated"}', false);
set role authenticated;
select t.ok((select x ->> 'status' = 'scheduled' from (select public.send_merchant_message(null, 'Lundi', '☀️', 'followers', 'fiche', current_setting('test.mon')::timestamptz) x) q), 'messages : programmé (lundi prochain)');
select t.fails($$select public.send_merchant_message(null, 'Lundi bis', null, 'all', 'fiche', current_setting('test.mon')::timestamptz + interval '3 hours')$$, 'messages programmés : un par jour aussi');
select set_config('test.tue', (public.send_merchant_message(null, 'Mardi', null, 'all', 'offers', current_setting('test.mon')::timestamptz + interval '1 day') ->> 'id'), false);
select t.ok((public.send_merchant_message(null, 'Mercredi', null, 'loyalty', 'fiche', current_setting('test.mon')::timestamptz + interval '2 days') ->> 'status') = 'scheduled', 'messages : 3e de la semaine accepté');
select t.fails($$select public.send_merchant_message(null, 'Jeudi', null, 'all', 'fiche', current_setting('test.mon')::timestamptz + interval '3 days')$$, 'messages : 4e de la même semaine refusé');
select t.ok(public.cancel_merchant_message(current_setting('test.tue')::uuid), 'messages : un message programmé s''annule');
select t.ok((public.send_merchant_message(null, 'Jeudi', null, 'all', 'fiche', current_setting('test.mon')::timestamptz + interval '3 days') ->> 'status') = 'scheduled', 'messages : place libérée par l''annulation');
reset role;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
set role authenticated;
select t.ok(not public.cancel_merchant_message((select id from merchant_messages limit 1)), 'messages : un autre restaurateur ne peut pas annuler (ni lire) ceux de Sam');
select t.ok((select count(*) = 0 from merchant_messages where merchant_id = 'aaaaaaaa-0000-0000-0000-000000000005'), 'messages : invisibles pour un autre restaurateur');
reset role;
-- Arrivée à l'heure (tâche planifiée) ; trop en retard : annulé
update merchant_messages set send_at = now() - interval '1 minute' where body = 'Lundi';
update merchant_messages set send_at = now() - interval '4 hours' where body = 'Mercredi';
set role service_role;
select t.ok(public.release_merchant_messages() >= 0, 'messages programmés : envoyés par la tâche planifiée');
reset role;
select t.ok((select status = 'sent' from merchant_messages where body = 'Lundi') and (select status = 'canceled' and note = 'Pas envoyée à temps' from merchant_messages where body = 'Mercredi'),
  'messages : parti à l''heure ; trop en retard (plus de 3 h) : annulé');
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select t.ok(t.affected($$update profiles set notify_messages = false where id = '33333333-3333-3333-3333-333333333333'$$) = 1, 'messages : la cliente les refuse dans ses réglages');
select t.fails($$select public.release_merchant_messages()$$, 'messages : envoi des messages programmés réservé au serveur');
reset role;
select t.ok((select count(*) = 0 from private.message_recipients('aaaaaaaa-0000-0000-0000-000000000005', 'all') where user_id = '33333333-3333-3333-3333-333333333333'), 'messages : plus envoyés à une cliente qui les refuse');
update profiles set notify_messages = true where id = '33333333-3333-3333-3333-333333333333';

-- ===== Carte de fidélité dans le Wallet (Apple, Google) =====
set role anon;
select t.ok((select not apple_on and not google_on from wallet_settings), 'wallet : réglages lisibles par tous (fermé par défaut)');
select t.fails($$select public.wallet_request('aaaaaaaa-0000-0000-0000-000000000005', 'apple')$$, 'wallet : visiteur sans compte refusé');
reset role;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select t.fails($$select public.wallet_request('aaaaaaaa-0000-0000-0000-000000000005', 'apple')$$, 'wallet : pas encore ouvert');
select t.fails($$update wallet_settings set apple_on = true$$, 'wallet : un client ne peut pas l''ouvrir');
reset role;
update wallet_settings set apple_on = true, google_on = true;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select t.fails($$select public.wallet_request('aaaaaaaa-0000-0000-0000-000000000005', 'apple')$$, 'wallet : carte arrêtée, pas d''ajout');
reset role;
select set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555","role":"authenticated"}', false);
set role authenticated;
insert into merchant_addons (merchant_id, addon) values ('aaaaaaaa-0000-0000-0000-000000000005', 'loyalty');
reset role;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333","role":"authenticated"}', false);
set role authenticated;
select set_config('test.w', public.wallet_request('aaaaaaaa-0000-0000-0000-000000000005', 'apple')::text, false);
select t.ok((select x ->> 'serial' ~ '^[0-9a-f]{32}$' and x ->> 'link' ~ '^[0-9a-f]{32}$' from (select current_setting('test.w')::jsonb x) q), 'wallet : la cliente obtient un lien de téléchargement Apple');
select t.ok((public.wallet_request('aaaaaaaa-0000-0000-0000-000000000005', 'google') ->> 'serial') = (current_setting('test.w')::jsonb ->> 'serial'), 'wallet : même carte pour Google');
select t.fails($$select * from wallet_passes$$, 'wallet : codes et jetons illisibles depuis le site');
select t.fails($$select public.wallet_pass_data(current_setting('test.w')::jsonb ->> 'serial')$$, 'wallet : données de la carte réservées au serveur');
select t.fails($$select public.wallet_pass_by_link(current_setting('test.w')::jsonb ->> 'link')$$, 'wallet : lien lu par le serveur seulement');
select t.fails($$select public.redeem_wallet_code('0000000000')$$, 'wallet : une cliente ne peut pas scanner');
reset role;
select set_config('test.wcode', (select code from wallet_passes where serial = current_setting('test.w')::jsonb ->> 'serial'), false);
select t.ok((select code ~ '^[0-9A-HJKMNP-TV-Z]{20}$' and auth_token ~ '^[0-9a-f]{40}$' and (select count(distinct code) = count(*) from wallet_passes) from wallet_passes
  where serial = current_setting('test.w')::jsonb ->> 'serial'), 'wallet : QR code de 20 caractères et jeton Apple tirés au hasard');
set role service_role;
select t.ok(public.wallet_pass_by_link(current_setting('test.w')::jsonb ->> 'link') = current_setting('test.w')::jsonb ->> 'serial', 'wallet : lien valable → carte');
select t.ok(public.wallet_pass_by_link('00000000000000000000000000000000') is null, 'wallet : lien inconnu → rien');
select t.ok((select x ->> 'code' = current_setting('test.wcode') and (x -> 'merchant' ->> 'name') = 'Chez Sam' and (x ->> 'balance')::int = 51 and x -> 'card' ->> 'unit' = 'point'
  from (select public.wallet_pass_data(current_setting('test.w')::jsonb ->> 'serial') x) q), 'wallet : la carte affiche le solde et le restaurant');
select t.ok(public.wallet_register('device-1', 'aabbccddeeff00112233445566778899aabbccdd', current_setting('test.w')::jsonb ->> 'serial') = 'created', 'wallet : iPhone inscrit (201)');
select t.ok(public.wallet_register('device-1', 'aabbccddeeff00112233445566778899aabbccdd', current_setting('test.w')::jsonb ->> 'serial') = 'exists', 'wallet : déjà inscrit (200)');
select t.ok((select jsonb_array_length(x -> 'serials') = 1 from (select public.wallet_serials('device-1', null) x) q), 'wallet : liste des cartes de l''appareil');
select set_config('test.wlast', (public.wallet_serials('device-1', null) ->> 'last'), false);
select t.ok((select jsonb_array_length(x -> 'serials') = 0 from (select public.wallet_serials('device-1', current_setting('test.wlast')::bigint) x) q), 'wallet : rien de nouveau depuis le dernier repère');
select public.claim_wallet_updates(500);
reset role;
update visits set visited_at = visited_at - interval '1 hour' where merchant_id = 'aaaaaaaa-0000-0000-0000-000000000005';
-- Sam scanne le QR code de la carte du Wallet de Léa
select set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555","role":"authenticated"}', false);
set role authenticated;
select set_config('test.wr', public.redeem_wallet_code(current_setting('test.wcode'))::text, false);
select t.ok((select x ->> 'status' = 'ok' and (x ->> 'wallet')::boolean and x ->> 'token' ~ '^[0-9A-HJKMNP-TV-Z]{10}$' and x -> 'loyalty' is not null
  from (select current_setting('test.wr')::jsonb x) q), 'wallet : QR code de la carte scanné en caisse → visite validée');
select t.ok((public.loyalty_add_purchase(current_setting('test.wr')::jsonb ->> 'token', 1000) ->> 'balance')::int = 71, 'wallet : montant de l''addition saisi après le scan de la carte');
select t.ok((public.redeem_wallet_code(current_setting('test.wcode')) ->> 'status') = 'duplicate', 'wallet : rescanné aussitôt → déjà validé');
select t.ok((public.redeem_wallet_code('ZZZZZZZZZZZZZZZZZZZZ') ->> 'status') = 'unknown', 'wallet : code inconnu');
reset role;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', false);
set role authenticated;
select t.ok((public.redeem_wallet_code(current_setting('test.wcode')) ->> 'status') = 'other_restaurant', 'wallet : carte d''un autre restaurant refusée');
reset role;
set role service_role;
select set_config('test.wq', public.claim_wallet_updates(500)::text, false);
select t.ok((select jsonb_array_length(x) = 1 and x -> 0 ->> 'serial' = current_setting('test.w')::jsonb ->> 'serial' and (x -> 0 ->> 'google')::boolean
  and x -> 0 -> 'tokens' = '["aabbccddeeff00112233445566778899aabbccdd"]' from (select current_setting('test.wq')::jsonb x) q), 'wallet : après la visite, la carte est à mettre à jour (iPhone et Google)');
select t.ok(jsonb_array_length(public.claim_wallet_updates(500)) = 0, 'wallet : file vidée (une alerte par changement)');
select public.requeue_wallet_updates(array[current_setting('test.w')::jsonb ->> 'serial', 'ffffffffffffffffffffffffffffffff']);
select t.ok((select jsonb_array_length(x) = 1 and x -> 0 ->> 'serial' = current_setting('test.w')::jsonb ->> 'serial'
  from (select public.claim_wallet_updates(500) x) q), 'wallet : échec passager → carte remise en file (carte inconnue ignorée)');
select t.ok((select jsonb_array_length(x -> 'serials') = 1 from (select public.wallet_serials('device-1', current_setting('test.wlast')::bigint) x) q), 'wallet : l''iPhone retrouve la carte changée');
select public.wallet_unregister('device-1', current_setting('test.w')::jsonb ->> 'serial');
reset role;
select t.ok((select count(*) = 0 from wallet_devices) and (select count(*) = 0 from wallet_registrations), 'wallet : carte retirée de l''iPhone → appareil oublié');
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555","role":"authenticated"}', false);
select t.fails($$ select public.requeue_wallet_updates(array['x']) $$, 'wallet : remise en file réservée au serveur');
reset role;
select set_config('request.jwt.claims', '', false);


-- ===== Carte personnalisable : design, anniversaire, expiration des tampons, e-mails rédigés, avis Google =====
reset role;
select set_config('request.jwt.claims', '', false);
-- (Inès : compte étudiant créé plus haut ; QR codes des scénarios précédents vieillis)
update visit_passes set created_at = created_at - interval '2 hours', expires_at = expires_at - interval '2 hours' where user_id = '66666666-6666-6666-6666-666666666666';
select set_config('test.card2', '{"mode":"custom","name":"Club Burger","unit":"visit","rewards":[{"at":4,"label":"Un menu offert"}],"color":"custom","bg":"#123456","icon":"🍔","stamp":"heart","shape":"square","layout":"stamps","birthday":{"label":"Un dessert offert","days":14},"expiry":{"type":"idle","days":60,"warn":7},"mail":{"welcome":true,"near":[1],"reward":true,"expiry":true,"texts":{"near":{"subject":"Encore {reste}, {prenom} !","body":"Plus que {reste} avant : {recompense}. À bientôt chez {restaurant}."}}}}', false);
select set_config('test.bad', '{"name":"Club","unit":"visit","rewards":[{"at":4,"label":"Un menu"}]}', false);
set role anon;
select t.ok((select count(*) = 6 and bool_and(private.loyalty_text_ok(value, key)) from jsonb_each(public.loyalty_mail_defaults())),
  'e-mails : 6 textes par défaut, lisibles par tous, tous valides');
reset role;
select set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555","role":"authenticated"}', false);
set role authenticated;
select t.fails(format($$update merchants set loyalty_card = %L where id = 'aaaaaaaa-0000-0000-0000-000000000005'$$, current_setting('test.bad')::jsonb || '{"color":"custom","bg":"#808080"}'), 'couleur libre trop peu lisible (texte blanc ou foncé) refusée');
select t.fails(format($$update merchants set loyalty_card = %L where id = 'aaaaaaaa-0000-0000-0000-000000000005'$$, current_setting('test.bad')::jsonb || '{"color":"ink","bg":"#123456"}'), 'couleur libre sans « custom » refusée');
select t.fails(format($$update merchants set loyalty_card = %L where id = 'aaaaaaaa-0000-0000-0000-000000000005'$$, current_setting('test.bad')::jsonb || '{"stamp":"skull"}'), 'forme de tampon hors liste refusée');
select t.fails(format($$update merchants set loyalty_card = %L where id = 'aaaaaaaa-0000-0000-0000-000000000005'$$, current_setting('test.bad')::jsonb || '{"birthday":{"label":"Un dessert","days":10}}'), 'anniversaire : durée hors liste refusée');
select t.fails(format($$update merchants set loyalty_card = %L where id = 'aaaaaaaa-0000-0000-0000-000000000005'$$, current_setting('test.bad')::jsonb || '{"expiry":{"type":"idle","days":20,"warn":7}}'), 'expiration : moins de 30 jours refusé');
select t.fails(format($$update merchants set loyalty_card = %L where id = 'aaaaaaaa-0000-0000-0000-000000000005'$$, current_setting('test.bad')::jsonb || '{"expiry":{"type":"idle","days":30,"warn":5}}'), 'expiration : relance hors liste (3, 7 ou 14 jours avant) refusée');
select t.fails(format($$update merchants set loyalty_card = %L where id = 'aaaaaaaa-0000-0000-0000-000000000005'$$, current_setting('test.bad')::jsonb || '{"mail":{"texts":{"near":{"subject":"Promo","body":"Commandez sur https://pirate.example"}}}}'), 'e-mail rédigé : lien refusé');
select t.fails(format($$update merchants set loyalty_card = %L where id = 'aaaaaaaa-0000-0000-0000-000000000005'$$, current_setting('test.bad')::jsonb || '{"mail":{"texts":{"near":{"subject":"Promo","body":"<b>Bonjour</b> {prenom}"}}}}'), 'e-mail rédigé : balise refusée');
select t.fails(format($$update merchants set loyalty_card = %L where id = 'aaaaaaaa-0000-0000-0000-000000000005'$$, current_setting('test.bad')::jsonb || '{"mail":{"texts":{"near":{"subject":"Bonjour {nom}","body":"Plus que {reste} !"}}}}'), 'e-mail rédigé : étiquette inconnue refusée');
select t.fails(format($$update merchants set loyalty_card = %L where id = 'aaaaaaaa-0000-0000-0000-000000000005'$$, current_setting('test.bad')::jsonb || '{"mail":{"texts":{"near":{"subject":"Avant le {date}","body":"Plus que {reste} !"}}}}'), 'e-mail rédigé : {date} réservée à l''expiration et à l''anniversaire');
select t.fails(format($$update merchants set loyalty_card = %L where id = 'aaaaaaaa-0000-0000-0000-000000000005'$$, current_setting('test.bad')::jsonb || '{"mail":{"texts":{"spam":{"subject":"Bonjour","body":"Plus que {reste} !"}}}}'), 'e-mail rédigé : relance inconnue refusée');
select t.ok(t.affected(format($$update merchants set loyalty_card = %L where id = 'aaaaaaaa-0000-0000-0000-000000000005'$$, current_setting('test.card2'))) = 1,
  'carte avancée enregistrée (couleur libre, cœurs carrés, anniversaire, expiration, e-mail rédigé)');
select t.fails($$update merchants set loyalty_expiry_from = now() - interval '1 year' where id = 'aaaaaaaa-0000-0000-0000-000000000005'$$, 'expiration : la date d''effet est tenue par la base');
select t.ok(t.affected($$update merchants set links = '{"google_review":"https://g.page/r/CdEf123_xyz/review"}' where id = 'aaaaaaaa-0000-0000-0000-000000000005'$$) = 1, 'avis Google : lien de la fiche Google enregistré');
select t.fails($$update merchants set links = '{"google_review":"https://pirate.example/review"}' where id = 'aaaaaaaa-0000-0000-0000-000000000005'$$, 'avis Google : lien hors Google refusé');
select t.fails($$update merchants set links = '{"google_review":"http://g.page/r/CdEf123/review"}' where id = 'aaaaaaaa-0000-0000-0000-000000000005'$$, 'avis Google : lien non sécurisé refusé');
reset role;
select t.ok((select loyalty_expiry_from > now() - interval '1 minute' and loyalty_active from merchants where id = 'aaaaaaaa-0000-0000-0000-000000000005'), 'expiration : jamais rétroactive (délai compté d''aujourd''hui)');
select t.ok((select x -> 'card' ->> 'fg' = '#ffffff' and x -> 'card' ->> 'bg' = '#123456' and x -> 'card' ->> 'stamp' = 'heart' and x -> 'card' ->> 'shape' = 'square'
  from (select private.wallet_pass_data(serial) x from wallet_passes where merchant_id = 'aaaaaaaa-0000-0000-0000-000000000005' limit 1) q), 'Wallet : couleur libre (texte blanc choisi), cœurs carrés');

-- Inès : anniversaire (jour et mois), première visite → bienvenue
select set_config('request.jwt.claims', '{"sub":"66666666-6666-6666-6666-666666666666","role":"authenticated"}', false);
set role authenticated;
select t.fails($$select public.set_my_birthday(2, 30)$$, 'anniversaire : 30 février refusé');
select t.fails($$update profiles set birth_month = 13, birth_day = 1 where id = '66666666-6666-6666-6666-666666666666'$$, 'anniversaire : mois impossible refusé');
select t.ok(public.set_my_birthday(extract(month from now() at time zone 'Europe/Paris')::int, extract(day from now() at time zone 'Europe/Paris')::int),
  'anniversaire : la cliente donne son jour et son mois');
select set_config('test.lt5', (select token from public.issue_visit_pass('aaaaaaaa-0000-0000-0000-000000000005')), false);
reset role;
select set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555","role":"authenticated"}', false);
set role authenticated;
select t.ok((select count(*) = 0 from profiles where birth_month is not null), 'anniversaire : jamais visible par le restaurateur');
select set_config('test.r', (public.redeem_visit_pass(current_setting('test.lt5')) -> 'loyalty')::text, false);
select t.ok((select (x ->> 'balance')::int = 1 and (x ->> 'expires_at')::timestamptz between now() + interval '59 days' and now() + interval '61 days'
  from (select current_setting('test.r')::jsonb x) q), '1re visite : 1 tampon, à utiliser dans les 60 jours sans visite');
reset role;
select t.ok((select count(*) = 1 from loyalty_mails where user_id = '66666666-6666-6666-6666-666666666666' and kind = 'welcome' and status = 'pending'
  and send_after > now() + interval '9 minutes'), 'bienvenue : relance mise en file (10 minutes après la visite)');
select t.ok((select count(*) = 0 from loyalty_mails where user_id = '66666666-6666-6666-6666-666666666666' and kind <> 'welcome'), 'bienvenue : une seule relance pour la première visite');
select t.ok((private.loyalty_upkeep(true) ->> 'birthday')::int = 1, 'anniversaire : cadeau offert à la cliente déjà venue');
select t.ok((private.loyalty_upkeep(true) ->> 'birthday')::int = 0, 'anniversaire : un seul cadeau par an');
select t.ok((select count(*) = 1 from loyalty_rewards where user_id = '66666666-6666-6666-6666-666666666666' and birthday and reward = 'Un dessert offert'
  and expires_at between now() + interval '13 days' and now() + interval '15 days'), 'anniversaire : cadeau valable 14 jours');
update loyalty_mails set send_after = now() where user_id = '66666666-6666-6666-6666-666666666666' and kind = 'welcome';
insert into loyalty_mails (merchant_id, user_id, kind, remaining, reward, created_at) values
  ('aaaaaaaa-0000-0000-0000-000000000005', '66666666-6666-6666-6666-666666666666', 'near', 3, 'Un menu offert', now() + interval '1 second');
set role service_role;
select set_config('test.claim2', (select jsonb_agg(x) from jsonb_array_elements(public.claim_loyalty_mails(50, false)) x where x ->> 'email' = 'ines@etu.fr')::text, false);
reset role;
select t.ok((select x ->> 'subject' = 'Bienvenue dans la carte fidélité de Chez Sam'
    and x ->> 'body' = E'Bonjour Inès,\nMerci pour votre visite ! Votre carte « Club Burger » est ouverte : vous avez 1 tampon. Prochaine récompense dans 3 tampons : Un menu offert.'
  from jsonb_array_elements(current_setting('test.claim2')::jsonb) x where x ->> 'kind' = 'welcome'), 'e-mail de bienvenue : texte par défaut rendu (prénom, carte, solde, prochaine récompense)');
select t.ok((select x ->> 'subject' = 'Joyeux anniversaire de la part de Chez Sam' and x ->> 'body' like '%vous offre : Un dessert offert. C''est valable jusqu''au ' || private.fr_day(now() + interval '14 days') || '%'
  from jsonb_array_elements(current_setting('test.claim2')::jsonb) x where x ->> 'kind' = 'birthday'), 'e-mail d''anniversaire : cadeau et date limite');
select t.ok((select x ->> 'subject' = 'Encore 3 tampons, Inès !' and x ->> 'body' = 'Plus que 3 tampons avant : Un menu offert. À bientôt chez Chez Sam.'
  from jsonb_array_elements(current_setting('test.claim2')::jsonb) x where x ->> 'kind' = 'near'), 'e-mail rédigé par le restaurateur : étiquettes remplacées');
select t.ok((select count(*) = 3 and bool_and(tab = 'loyalty') from notifications where user_id = '66666666-6666-6666-6666-666666666666' and kind = 'loyalty'),
  'relances : une notification chacune (objet en titre), ouvre l''onglet fidélité');
select t.ok(private.loyalty_render('Bonjour {prenom}, merci {prenom} !', '{"prenom":""}') = 'Bonjour, merci !', 'e-mails : prénom inconnu, ponctuation nettoyée');
select t.ok(private.loyalty_render('{restaurant} {date}', '{"restaurant":"Chez {date}","date":"1er mars"}') = 'Chez (date) 1er mars', 'e-mails : accolades des noms neutralisées');
set role service_role;
select public.finish_loyalty_mail((x ->> 'id')::uuid, true) from jsonb_array_elements(current_setting('test.claim2')::jsonb) x;
reset role;

-- Expiration : relance 7 jours avant, remise à zéro, nouvelle carte à la visite suivante
update merchants set loyalty_expiry_from = now() - interval '100 days' where id = 'aaaaaaaa-0000-0000-0000-000000000005';
update loyalty_members set last_visit_at = now() - interval '55 days', last_at = now() - interval '55 days', cycle_started_at = now() - interval '55 days'
 where user_id = '66666666-6666-6666-6666-666666666666';
select t.ok((private.loyalty_upkeep(true) ->> 'expiry')::int = 1, 'expiration : relance 7 jours avant la remise à zéro');
select t.ok((private.loyalty_upkeep(true) ->> 'expiry')::int = 0, 'expiration : une seule relance par date');
set role service_role;
select set_config('test.claim3', (select jsonb_agg(x) from jsonb_array_elements(public.claim_loyalty_mails(50, false)) x where x ->> 'email' = 'ines@etu.fr')::text, false);
reset role;
select t.ok((select x ->> 'subject' = 'Chez Sam : votre carte sera remise à zéro le ' || private.fr_day(now() + interval '5 days') and x ->> 'body' like '%Vous avez 1 tampon sur votre carte%'
  from jsonb_array_elements(current_setting('test.claim3')::jsonb) x where x ->> 'kind' = 'expiry'), 'e-mail d''expiration : date de la remise à zéro et solde');
select set_config('request.jwt.claims', '{"sub":"66666666-6666-6666-6666-666666666666","role":"authenticated"}', false);
set role authenticated;
select t.ok((select (x ->> 'balance')::int = 1 and (x ->> 'expires_at')::timestamptz between now() + interval '4 days' and now() + interval '6 days' and (x ->> 'birthday_set')::boolean
  and x -> 'birthday' ->> 'label' = 'Un dessert offert' and jsonb_array_length(x -> 'available') = 1 and (x -> 'available' -> 0 ->> 'birthday')::boolean
  from (select public.my_loyalty('aaaaaaaa-0000-0000-0000-000000000005') x) q), 'la cliente voit la date d''expiration et son cadeau d''anniversaire');
reset role;
update loyalty_members set last_visit_at = now() - interval '61 days' where user_id = '66666666-6666-6666-6666-666666666666';
select set_config('request.jwt.claims', '{"sub":"66666666-6666-6666-6666-666666666666","role":"authenticated"}', false);
set role authenticated;
select t.ok((public.my_loyalty('aaaaaaaa-0000-0000-0000-000000000005') ->> 'balance')::int = 0, 'expiration : solde affiché à zéro dès la date passée');
reset role;
select t.ok((private.loyalty_upkeep(true) ->> 'reset')::int = 1, 'expiration : tampons remis à zéro par la tâche planifiée');
select t.ok((select balance = 0 and expired_points = 1 and expired_at > now() - interval '1 minute' and cycle_started_at is null from loyalty_members
  where user_id = '66666666-6666-6666-6666-666666666666'), 'expiration : remise à zéro notée (1 tampon perdu)');
select t.ok((select count(*) = 1 from wallet_updates) or not exists (select 1 from wallet_passes w where w.user_id = '66666666-6666-6666-6666-666666666666'),
  'expiration : carte du Wallet à mettre à jour (si ajoutée)');
select set_config('request.jwt.claims', '{"sub":"66666666-6666-6666-6666-666666666666","role":"authenticated"}', false);
set role authenticated;
select t.ok((select x -> 'history' -> 0 ->> 'kind' = 'expired' and (x -> 'history' -> 0 ->> 'points')::int = 1 from (select public.my_loyalty('aaaaaaaa-0000-0000-0000-000000000005') x) q),
  'expiration : visible dans l''historique de la cliente');
reset role;
-- Visite après la date (tâche pas encore passée) : remise à zéro au moment de la visite, puis le nouveau tampon
update visits set visited_at = visited_at - interval '1 hour' where merchant_id = 'aaaaaaaa-0000-0000-0000-000000000005';
update loyalty_members set balance = 2, last_visit_at = now() - interval '61 days' where user_id = '66666666-6666-6666-6666-666666666666';
select set_config('request.jwt.claims', '{"sub":"66666666-6666-6666-6666-666666666666","role":"authenticated"}', false);
set role authenticated;
select set_config('test.lt6', (select token from public.issue_visit_pass('aaaaaaaa-0000-0000-0000-000000000005')), false);
reset role;
select set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555","role":"authenticated"}', false);
set role authenticated;
select t.ok((select (x ->> 'expired')::int = 2 and (x ->> 'balance')::int = 1 and (x ->> 'welcome')::int = 0
  from (select public.redeem_visit_pass(current_setting('test.lt6')) -> 'loyalty' x) q), 'visite après expiration : 2 tampons perdus, nouvelle carte à 1 tampon');
select t.ok((select (x ->> 'birthdays_365')::int = 1 and (x ->> 'expired_30')::int = 1 from (select public.my_loyalty_stats() x) q), 'statistiques : cadeaux d''anniversaire et cartes expirées');
-- Règle changée (date fixe, 90 jours) : le délai repart d'aujourd'hui pour tout le monde
update merchants set loyalty_card = jsonb_set(loyalty_card, '{expiry}', '{"type":"fixed","days":90,"warn":14}') where id = 'aaaaaaaa-0000-0000-0000-000000000005';
reset role;
select t.ok((select private.loyalty_expiry(m.loyalty_card, m.loyalty_expiry_from, mem) between now() + interval '89 days' and now() + interval '91 days'
  from loyalty_members mem join merchants m on m.id = mem.merchant_id where mem.user_id = '66666666-6666-6666-6666-666666666666'), 'expiration « date fixe » : 90 jours, comptés à partir du changement');
select set_config('request.jwt.claims', '', false);

\set QUIET off
select (case when ok then '  ✔ ' else '  ✘ ' end) || label as resultat from t.results order by n;
select count(*) filter (where not ok) as echecs, count(*) as total from t.results;
