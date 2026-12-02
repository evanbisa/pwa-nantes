# Sécurité et mise en ligne : où on en est (30 octobre 2026)

> Mémo à relire quand on reprend « le sujet de la sécurité ».
> Tout ce qui est marqué ✅ est fait et vérifié ; la section « Ce qu'il te reste à faire » liste
> les seules actions qui ne peuvent pas être faites à ta place.

## Les 20 points de sécurité (30 octobre 2026)

> **Mise en ligne en cours** : le code, les tests et le site sont publiés. Restent à appliquer sur le projet Supabase,
> dès ta confirmation (question posée par Supabase) : la migration `20261102090000_security_hardening`, le jeton du
> ménage nocturne, la migration `20261103090000_backup_role` et les nouvelles versions des fonctions serveur. D'ici là,
> les points 3 (ménage), 9, 11, 12 (côté stockage) et 13 restent dans leur état précédent en ligne.

| # | Point | État | Comment c'est garanti (et vérifié) |
|---|---|---|---|
| 1 | Clés dans un fichier `.env` | ✅ | Aucun secret dans le code : secrets des fonctions dans Supabase › Edge Functions › Secrets, ceux des sauvegardes dans GitHub › Secrets ; modèle local `web/supabase/functions/.env.example`. Contrôle automatique à chaque envoi (`scripts/check-secrets.mjs`, workflow « Contrôle des secrets ») et sur les sites publiés (`check-live.mjs`). |
| 2 | `.env` dans le `.gitignore` | ✅ | `.gitignore` (racine) : `.env`, `.env.*` sauf `.env.example` ; `web/.gitignore` idem (seul `web/.env.production`, valeurs publiques, est suivi). |
| 3 | Limite d'essais sur la connexion | ✅ | Serveur : limite par adresse IP de Supabase Auth ; inscription des clients plafonnée par IP (empreinte) et au total. Page : après 4 échecs, attente croissante (30 s, 1 min… 5 min au plus), 1 min si le serveur dit « trop de demandes », maintenue au rechargement. Anti-robots Cloudflare Turnstile prêt (connexion, inscription, mot de passe oublié, renvoi de code, Google) : à activer (voir plus bas). Tests : e2e24 A. |
| 4 | RLS activée | ✅ | Toutes les tables, avec des règles par rôle ; 311 scénarios (visiteur, client, restaurateur, serveur, rôle de sauvegarde) à chaque modification, aussi sur GitHub (PostgreSQL 17, job « regles-base ») ; contrôle hebdomadaire depuis Internet (`check-supabase.mjs`) ; conseiller de sécurité Supabase. |
| 5 | Mots de passe hachés | ✅ | Supabase Auth (bcrypt) ; aucune table du site ne contient d'e-mail ni de mot de passe (vérifié par un scénario). Mot de passe du rôle de sauvegarde tiré par la base et gardé haché (SCRAM). |
| 6 | Droits vérifiés côté serveur | ✅ | Règles RLS et déclencheurs de la base (dates posées par la base, durées, quotas, conditions de publication), fonctions à droits élevés rangées dans `private`, fonctions serveur qui vérifient la session. La page ne fait qu'afficher. |
| 7 | Clé publique côté client seulement | ✅ | Pages : clé publiable Supabase, identifiant Google, clé de site Turnstile (publiques par nature). Vérifié sur les sites publiés à chaque publication. **Reste à faire** : couper les anciennes clés `anon` / `service_role` (voir plus bas). |
| 8 | HTTPS partout | ✅ | Hébergeurs en HTTPS, HSTS 1 an (le navigateur refuse ensuite tout accès non chiffré), `upgrade-insecure-requests` (CSP), API Supabase en HTTPS, connexion des sauvegardes à la base chiffrée (TLS exigé). |
| 9 | Sessions qui expirent | ✅ | Jeton d'accès d'une heure ; sessions fermées après 30 jours sans utilisation et 180 jours au plus (ménage nocturne) ; déconnexion = session supprimée côté serveur. Session refusée : déconnexion propre (e2e24 D). |
| 10 | Saisies vérifiées avant la base | ✅ | Dans la page (format) **et** côté serveur : contraintes et déclencheurs de la base (menus, horaires, zone, durées, longueurs), fonctions qui valident chaque champ (e-mail, âge, prénom, conditions, SIRET avec clé et répertoire Sirene). Requêtes paramétrées (pas d'injection SQL), textes affichés sans HTML + CSP à empreintes (pas d'injection de script). |
| 11 | Taille maximale des fichiers | ✅ | Limite par stockage (Supabase Storage) + contrôle dans la page (justificatifs 10 Mo) + nombre de fichiers par compte (photo de profil 5, photos 40, stories 150, justificatifs 20). Tests : e2e24 E, scénarios RLS. |
| 12 | Types de fichiers vérifiés | ✅ | Justificatifs : contenu réel lu (signature PDF, JPEG, PNG), un fichier renommé est refusé ; photos réencodées en JPEG par la page ; extensions autorisées imposées par les règles du stockage (SVG, HTML, programmes refusés, même par l'API directe). Tests : e2e24 E. |
| 13 | CORS configuré | ✅ | Fonctions serveur : seuls les sites FlashMiam (Vercel, Cloudflare, GitHub Pages) ; `localhost` uniquement dans la copie de test. Une seule liste (`_shared/cors.ts`), testée. |
| 14 | Messages d'erreur détaillés coupés | ✅ | À l'écran : messages en français écrits pour l'utilisateur, sinon un message générique ; le détail technique (table, contrainte, adresse interne) ne quitte jamais la console. Fonctions : réponse générique, détail dans leurs journaux. Tests : e2e24 F. |
| 15 | Console non bavarde | ✅ | Aucun message de diagnostic en usage normal (vérifié sur tous les parcours d'e2e24) ; seulement des avertissements en cas d'échec. Journaux des fonctions : erreurs seules, sans donnée personnelle. |
| 16 | Un seul message pour e-mail et mot de passe | ✅ | Connexion : « E-mail ou mot de passe incorrect » dans tous les cas ; mot de passe oublié : même réponse qu'un compte existe ou non ; inscription restaurateur avec une adresse prise : même écran du code. Inscription des clients : idem dès que la confirmation par e-mail est activée (point 19). Tests : e2e24 A, B, C, H. |
| 17 | Webhooks signés | ✅ | `whop-webhook` : signature HMAC-SHA256 (Standard Webhooks), horodatage, rejeu impossible, refus sans secret. Ménage nocturne (`purge`) protégé par un jeton tiré par la base (`private.app_secrets`). Tests unitaires. |
| 18 | Dépendances à jour | ✅ | 0 faille connue dans ce qui est servi aux visiteurs (`npm audit --omit=dev`, `vendor/` dont les lecteurs de QR code) ; 31 octobre : faille moyenne GHSA-g3hv-75wg-m249 (minimatch) dans les outils de développement ESLint seulement, jamais servis — correctif publié il y a 4 jours, incompatible avec les extensions ESLint, attendu par Dependabot ; Next 16.4.3, React 19.3.1, supabase-js 2.118.0 ; MapLibre 6.18.0 depuis le 28 novembre (corrections iOS : carte qui ne chargeait plus après un passage en arrière-plan ; la série 5 avait une faille critique, GHSA-jrc7-96c5-q579) ; TypeScript 6.0.3 (dernière version prise en charge par le lint). Dependabot chaque semaine (7 jours d'attente pour une nouvelle version) et contrôle hebdomadaire des failles, bibliothèques copiées dans `vendor/` comprises ; actions GitHub épinglées. |
| 19 | Confirmation par e-mail à l'inscription | ✅ restaurateurs, ⏳ clients | Restaurateurs : code par e-mail. Clients : interrupteur prêt et testé (`app_settings.client_email_confirmation` : écran du code, renvoi, rien ne trahit un compte existant), **à activer quand l'envoi d'e-mails sera fiable** (Resend). Comptes jamais confirmés supprimés après 7 jours. |
| 20 | Sauvegarde automatique | ✅ prête, ⏳ à brancher | Chaque nuit : copie complète par un rôle en lecture seule, chiffrée (AES-256), gardée 30 jours, **restaurée pour vérification** ; ticket d'alerte en cas d'échec ; restauration en un clic (`restauration.yml`). Mode d'emploi : `web/supabase/backup/README.md` (3 étapes à faire une fois). |

## Audit du 28 novembre 2026

Méthode du skill `security-audit` (Cloudflare) : une faille doit franchir une vraie limite de confiance et être
prouvée par le code. Relecture critique avec les skills de Trail of Bits (`sharp-edges`, `fp-check`,
`supply-chain-risk-auditor`). Lecture seule de la base en production (outil Supabase), aucun test sur le site en
ligne.

**Périmètre**
- Base : règles RLS de toutes les tables, droits par colonne, déclencheurs, fonctions à droits élevés, espaces de
  stockage, contraintes.
- Les 8 fonctions serveur.
- Pages : injection de script, liens, redirections, messages entre fenêtres, service worker.
- En-têtes HTTP et CSP de la carte et de `web/`.
- Workflows GitHub Actions, dépendances npm et `vendor/`.

**Corrigé**

| Constat | Correction |
|---|---|
| 9 alertes « modérées » sur les outils de développement (ESLint → `minimatch`, déni de service par motif). Non exploitable : rien n'est envoyé aux visiteurs. | `npm audit fix` et ESLint 10.16 : `npm audit` → 0 faille, outils compris. |

**Vérifié, rien à corriger**
- **Tables** : RLS sur toutes. Seules 7 acceptent des écritures des comptes connectés, et seulement sur les colonnes
  prévues (droits par colonne).
- **Rôles** : un client ne peut pas changer son rôle. À l'inscription, seuls « client » et « restaurateur » sont
  possibles (`handle_new_user`).
- **Fiches** : impossible de se publier sans SIRET vérifié, attestation, abonnement et validation de l'équipe
  (`merchants_guard`).
- **Avis** : l'auteur ne peut pas écrire la réponse, et le restaurateur ne peut ni changer la note ni le texte d'un
  client (`reviews_guard`).
- **QR code de visite** :
  - code de 10 caractères, impossible à deviner ;
  - valable 75 s, utilisable une fois ;
  - validé seulement par le restaurant concerné ou son équipe ;
  - pas de double validation en 20 minutes.
- **Fonctions privilégiées** : toutes ont `search_path` vide. Celles du site sont des relais vers `private`, qui
  vérifient l'appelant.
- **Fonctions serveur** :
  - session vérifiée quand il le faut, taille des requêtes bornée, CORS limité aux sites FlashMiam ;
  - signature des webhooks Whop vérifiée (HMAC, comparaison en temps constant, 5 min contre le rejeu) ;
  - retour après paiement limité au site ;
  - `send-push` sans session : il n'envoie que des alertes déjà écrites par la base, vers les services d'alertes
    officiels.
- **Pages** : aucun texte venant de l'extérieur n'est inséré comme HTML. Les liens des restaurants sont imposés en
  `https://` par la base. Les redirections ne mènent qu'au site ou à Whop.
- **En-têtes** : CSP à empreintes (aucun script inline libre), HSTS, `frame-ancestors`, `nosniff`,
  `Permissions-Policy`.
- **Actions GitHub** : épinglées par empreinte, permissions minimales, pas de `pull_request_target`, aucun texte
  extérieur injecté dans une commande.

**Écarté (pas de risque réel)**
- `merchants.review_note` lisible par les visiteurs : la note est effacée à la validation, et une fiche refusée
  repasse en brouillon, invisible des visiteurs (0 cas en base).
- `merchants.user_id` lisible : un identifiant n'ouvre aucun accès. La page s'en sert pour reconnaître la fiche de son
  propriétaire.
- Rapports d'erreurs et statistiques ouverts aux visiteurs : longueurs bornées, données personnelles effacées,
  plafonds par jour.

**À vérifier ou régler par toi** (impossible d'ici : réglages du tableau de bord)
1. Supabase › Edge Functions › Secrets : `ALLOW_TEST_SIRET` doit être absent, ou différent de `true`, avant le
   lancement. Sinon, n'importe quel compte restaurateur peut créer une fiche « test » publiée sans validation de
   l'équipe (un abonnement payé reste exigé).
2. Supabase › Edge Functions › Secrets : `TURNSTILE_SECRET_KEY` doit être renseigné, sinon l'anti-robots de
   l'inscription des clients est inactif.
3. Supabase › Authentication › Password security :
   - longueur minimale de 8 et exigences (majuscule, chiffre, symbole), comme sur le site : l'inscription des
     restaurateurs passe par Supabase Auth, qui applique ses propres règles ;
   - « Leaked password protection » (offre Pro).

## Ce qui est fait ✅

### Base de données Supabase (projet « FlashMiam project », `fnypgfyxbyaqrnklhjxc`, région Stockholm, UE)
- Tables `profiles` (étudiants / restaurateurs), `merchants` (fiches publiques), `merchant_private` (SIRET),
  avec la **RLS activée sur toutes les tables** et des privilèges accordés explicitement.
  Migrations : `supabase/migrations/20261020090000_init.sql`, `…093000_hardening.sql`, `…100000_follows_stats.sql`, `…101000_visitors_tidy.sql`.
- Abonnements et statistiques (`follows`, `merchant_stats`, `merchant_visitors`) : un étudiant ne voit que ses propres
  abonnements ; un restaurateur ne voit que des **chiffres** (abonnés, vues, personnes, clics), jamais qui le suit
  ou le consulte. Les compteurs ne s'incrémentent que via `track_merchant_event` ; personne ne peut les modifier en direct.
- Mots de passe et e-mails : gérés par Supabase Auth (mots de passe hachés), jamais copiés dans nos tables.
- Le SIRET est dans une table à part : lisible par le seul restaurateur concerné, modifiable par le serveur seulement.
- Un restaurateur ne peut modifier que sa propre fiche ; il ne peut ni changer son SIRET, ni se déclarer vérifié,
  ni toucher la fiche d'un autre, ni republier une fiche suspendue.
- La base refuse de publier une fiche sans SIRET vérifié par le serveur ou incomplète
  (adresse dans la zone, description, 1 photo, 1 service).
- Analyse de sécurité de Supabase (Advisors) : **0 alerte**.
- 16 scénarios de sécurité rejoués sur la vraie base (transaction annulée, aucune donnée laissée),
  116 scénarios sur une base locale (`npm run db:test`).

### Stories et promotions (migration `20261021090000_stories_promotions.sql`, appliquée — 0 alerte de sécurité)
- Lecture publique (visiteurs compris) des seules stories non expirées et promotions en cours des fiches en ligne.
- Le restaurateur ne publie / supprime que sur sa fiche ; la base impose 24 h maximum par story,
  la fin des promos du jour (minuit) et de la semaine (dimanche soir), 10 stories et 6 promotions au plus.
- Photos : stockage `stories` (5 Mo, JPG/PNG/WebP), dépôt uniquement dans le dossier de sa propre fiche.

### Site relié à Supabase (migration `20261022090000_onboarding_storage.sql`, appliquée — 0 alerte de sécurité)
- Le site (`index.html`) n'enregistre plus rien sur l'appareil : comptes (Supabase Auth, code à 6 chiffres par e-mail),
  fiches, photos, justificatifs, abonnés, statistiques, stories et promotions sont partagés entre tous les appareils.
  Seuls la session de connexion et les préférences (thème, accord de localisation) restent dans le navigateur.
- Bibliothèque `supabase-js` 2.118.0 servie par le site lui-même (`vendor/`), sans dépendre d'un CDN.
- Inscription restaurateur : la base exige pour la mise en ligne un SIRET vérifié par le serveur, l'attestation sur
  l'honneur (`merchants.honor_at`) et un abonnement actif (`merchant_subscriptions`, mode « démonstration » seulement
  côté restaurateur ; le paiement réel, par Whop, est réservé au serveur).
- Stockage `photos` (public, 5 Mo, JPG/PNG/WebP) et `documents` (privé, 10 Mo, PDF/JPG/PNG) : chacun ne dépose, lit
  et supprime que dans le dossier de sa propre fiche ; personne d'autre ne voit les justificatifs.
- **SIRET de test** `999 999 999 00009` (établissement fictif, sans appel à Sirene) : fiche marquée « de test »
  (`merchants.is_test`, fixé par le serveur seulement). **Refusé par défaut** depuis le 30 octobre 2026 : la fonction
  ne l'accepte que si `ALLOW_TEST_SIRET=true`. **Réactivé le 12 novembre 2026** pour les essais côté restaurateur :
  bouton « SIRET de test » de retour sur le site (`testSiret` rempli) ; à retirer avant l'ouverture au public
  (`testSiret: ''` et secret `ALLOW_TEST_SIRET` supprimé ou à `false`).
- Fonction `delete-account` (déployée) : « Supprimer mon compte » efface les fichiers de la fiche (photos, stories,
  justificatifs) puis le compte, et tout ce qui lui est lié en cascade.
- Tests : 116 scénarios de sécurité (`npm run db:test`) ; 12 tests des fonctions serveur ; 378 vérifications dans un
  navigateur sur une copie locale de Supabase (plusieurs « appareils » qui voient les mêmes données).

### Avis, notifications, alertes push (migration `20261023090000_reviews_notifications.sql`)
- Avis : un par client et par restaurant en ligne ; nom affiché fixé par la base (« Léa M. », jamais l'e-mail) ;
  le restaurateur répond et signale, mais ne peut ni noter sa fiche, ni modifier ou supprimer un avis.
- Notifications créées uniquement par la base (promo ou story d'un restaurant suivi, nouvel avis, réponse) selon les
  réglages de chacun ; anti-rafale (10 promos par restaurant et par jour, 1 story toutes les 6 h) ; effacées après 60 jours.
- Alertes push : la fonction `send-push` ne transmet que des notifications existantes, récentes et pas encore envoyées
  (réservées une par une par la base), à leurs seuls destinataires — aucun secret partagé. Messages chiffrés de bout en
  bout (le service d'alertes du navigateur ne peut pas les lire) ; seuls les services d'alertes connus sont appelés
  (pas d'appel vers une adresse quelconque) ; un appareil désabonné est oublié ; déconnexion = appareil désabonné.
- Clés VAPID créées par la fonction et gardées dans `push_config` : aucune politique RLS, donc illisible depuis le site.
- Tests : 167 scénarios de sécurité ; 19 tests des fonctions serveur (dont le déchiffrement complet d'une alerte et la
  signature VAPID), chiffrement vérifié avec l'implémentation de référence `http_ece` ; 93 vérifications navigateur de
  plus (recherche, avis, notifications, alerte push reçue et déchiffrée, partage), en mode jour et en mode nuit.

### Espace restaurateur et statistiques détaillées (migration `20261024090000_analytics.sql`)
- Mesuré : d'où vient chaque visite (carte, liste, recherche, offres, story, notification, lien partagé), heure des vues,
  partages, onglet Avis, lien Google, vues / « j'aime » / clics de chaque story, clics sur chaque offre, « j'aime » des
  plats, désabonnements, clients qui reviennent.
- **Le restaurateur ne reçoit que des totaux** (`my_merchant_analytics`, sa fiche uniquement, 90 jours au plus) : les tables
  par personne (`merchant_event_visitors`, `merchant_view_hours`, `story_viewers`, `promo_clicks`) ont une règle
  « aucun accès direct » ; `story_likes` et `dish_likes` ne laissent lire à chacun que ses propres « j'aime ».
- Un seul point d'entrée pour le site, `track_visit` : liste fermée d'évènements et de provenances, fiche en ligne
  obligatoire, story / offre vérifiées comme appartenant à la fiche, visites du restaurateur sur sa fiche ignorées.
- « J'aime » : story encore en ligne ou plat présent sur la carte, jamais sur sa propre fiche, une fois par personne.
- Historique effacé après 90 jours ; stories gardées 30 jours après leur fin (visibles par leur seul restaurateur) pour
  leurs chiffres, puis supprimées avec leur photo. Pages Confidentialité mise à jour.
- Fiche « masquée temporairement » (`merchants.is_open`, déjà modifiable par son seul propriétaire) : invisible partout.
- **Entièrement en ligne** (23 octobre 2026) : les trois premiers morceaux appliqués par l'outil Supabase, le dernier
  (`track_visit` et « j'aime », `web/supabase/manual/analytics_4_tracking_likes.sql`) collé dans le SQL Editor.
  Vérifié : code identique à la version testée, droits conformes, 0 nouvelle alerte de sécurité ; contrôlé aussi
  chaque semaine par `verifications.yml` (fonctions présentes, réservées comme prévu, données par personne illisibles).
- Tests : 197 scénarios de sécurité ; 599 vérifications dans un navigateur (dont 70 pour l'espace restaurateur :
  chiffres exacts après les actions de trois clients, confidentialité, téléphone 320 px, ordinateur, et 5 pour le
  fonctionnement en attendant le dernier morceau).

### Cookies : choix au premier lancement (23 octobre 2026)
- Fenêtre « Vos choix de cookies » avant tout : « Tout refuser » et « Tout accepter » identiques, « Personnaliser »
  (statistiques de fréquentation, services Google ; tout est désactivé par défaut). Choix gardé 6 mois puis redemandé,
  modifiable dans Profil › Cookies.
- Sans accord : aucune statistique envoyée, script Google (connexion) non chargé, pas de carte Google Maps.
- Police Roboto servie par le site (`vendor/fonts`, licence OFL) : plus aucun appel à Google au chargement.
- Page Confidentialité : section « Cookies » réécrite ; statistiques fondées sur le consentement.
- Tests : 29 vérifications dans un navigateur (avant le choix, refus, accord après coup, choix de plus de 6 mois,
  clavier, téléphone 320 px, ordinateur).

### Forte affluence (23 octobre 2026)
- **Réseau** : délai maximal (15 s pour une lecture, 30 s pour une écriture), nouvelles tentatives des seules lectures
  (serveur saturé 429/5xx, réseau coupé), espacées au hasard ; les écritures ne sont jamais envoyées deux fois.
  Les tentatives intégrées à supabase-js sont coupées (`db.retry: false`) pour ne pas se multiplier.
  Bandeau d'état (connexion difficile, hors connexion, très demandé + « Réessayer »).
- **Plus de déconnexion sur une panne** : au démarrage, seule une session refusée par le serveur déconnecte ;
  serveur saturé = nouvelles tentatives puis écran « FlashMiam est très demandé » avec « Réessayer », session gardée.
- **Données** : plus d'effacement des promos/stories si une partie des lectures échoue ; réponses obsolètes ignorées ;
  copie locale des fiches publiques (carte affichée tout de suite, même serveur injoignable).
- **Anti-rafale** : une story ou promo publiée arrive avec le message du temps réel (0 requête) ; un autre changement
  ne fait relire que ce restaurant, après 0,5 à 3 s au hasard ; actualisation de secours incrémentale (≈ 8 fois moins
  de données) toutes les 4 à 6 min (2 min sans temps réel) ; onglet caché 3 min = connexion temps réel fermée ;
  serveur temps réel complet (≈ 200 connexions en offre gratuite) = pause de 10 min, relève régulière à la place ;
  notifications : en direct, relève de secours toutes les 5 min (1 min sans temps réel).
- **Base** (`20261025090000_perf.sql`, appliquée) : index sur la fin des stories et promotions, le site ne lit plus que
  celles en cours (17,7 ms → 3 ms par visiteur avec 30 jours d'historique, et ça ne grossit plus avec le temps).
- **Fichiers** : MapLibre et les polices servis par le site (plus de dépendance à unpkg ni à Google Fonts), MapLibre
  chargé en parallèle ; service worker : bibliothèques gardées sur l'appareil, page disponible hors connexion,
  Supabase et tuiles jamais interceptées (routage statique) ; en-têtes de cache sur Vercel.
- **Test de charge** (copie locale de 1,9 million de lignes, 300 visiteurs simultanés) : rafale « story publiée »
  1 200 requêtes / 3,5 s médiane → 0 requête ; fiche modifiée : 3 petites lectures de 3 ms ; 300 visites simultanées
  toutes comptées. 4G lente : visite suivante en 1,5 s (168 Ko) contre 5,3 s la première fois.
- Tests : 39 vérifications « forte affluence » (503, lenteur, hors connexion, temps réel simulé, cache, service worker,
  8 visiteurs en même temps).

### Inscription en questions, sexe et âge (24 octobre 2026, migration `20261026090000_demographics.sql`)
- Inscription d'un client en une question par écran (prénom, sexe, âge, e-mail, mot de passe + confirmation),
  avec progression, retour en arrière, clavier complet, brouillon de l'onglet (jamais le mot de passe) et confettis à l'arrivée.
  Un nouveau compte Google répond aux deux questions sexe et âge (l'âge peut être passé).
- `profiles.gender` (`female`, `male`, `other`, ou vide = « Je préfère ne pas le dire ») et `profiles.birth_year`
  (déduite de l'âge) : facultatifs, contrôlés par la base (liste fermée ; années absurdes ou moins de 15 ans ignorées à
  l'inscription), modifiables seulement par leur propriétaire (droit de mise à jour limité à ces colonnes), illisibles par les autres.
- 15 ans minimum (âge du consentement numérique en France), affiché dans les conditions d'utilisation.
- Restaurateur : « Votre public » = totaux par sexe et tranche d'âge des clients venus sur la période, renvoyés par
  la base **seulement à partir de 5 personnes** (sinon rien), sans aucun identifiant.
- Tests : 11 scénarios de sécurité ajoutés (208 au total) et 60 vérifications de bout en bout (inscription, profil, public).

### Revue de sécurité approfondie (24 octobre 2026)
Audit complet de la base en ligne (droits table par table et colonne par colonne, fonctions, stockage, temps réel,
durées de conservation), des fonctions serveur, du site (affichage de données, liens, scripts), du dépôt et des
publications. Corrigé :
- **Avis** : l'identifiant du compte de l'auteur n'est plus lisible par personne (il permettait de relier tous les avis
  d'une même personne) ; chacun retrouve les siens par `my_reviews()`. Les avis ne sont plus diffusés en temps réel
  (le site ne les écoutait pas, et chaque avis complet partait à quiconque s'abonnait).
- **Statistiques impossibles à gonfler** : un visiteur sans compte ne fait plus rien compter (avant, un script pouvait
  ajouter des millions de vues à un restaurant) ; au plus 50 actions comptées par personne, par fiche et par jour ;
  l'ancien compteur direct `track_merchant_event` est fermé.
- **Photos des fiches** : seulement des fichiers du stockage FlashMiam, dans le dossier de la fiche. Avant, une adresse
  vers un site tiers était acceptée : une « photo » pouvait servir à pister l'adresse IP de chaque visiteur.
- **Durées de conservation réellement appliquées** : la page Confidentialité annonçait 90 jours, mais les visites
  par personne n'étaient jamais effacées. Désormais, chaque nuit (2 h 17 UTC, `pg_cron` → fonction `purge`) :
  notifications après 60 jours, données par personne après 90 jours, totaux sans donnée personnelle après 180 jours,
  stories 30 jours après leur fin avec leur photo (retirée du stockage). Vérifié en ligne (réponse 200, 9 tables traitées).
- **Politique de sécurité du contenu (CSP)** sur toutes les pages : seuls les scripts du site, autorisés par leur
  empreinte, peuvent s'exécuter ; connexions limitées à Supabase, aux tuiles de la carte, au géocodage et à Google
  (connexion). Vérifié : un script injecté, un attribut `onerror` (XSS), un envoi de données vers un autre site, un pixel
  de pistage et `eval` sont bloqués. Recalculée automatiquement à chaque publication (`scripts/csp.mjs`).
  Google Maps (moteur de carte facultatif, inutilisé) n'est pas autorisé : sa liste de domaines affaiblirait la
  politique ; `csp.mjs` refuse de publier une page où une clé Google Maps serait ajoutée sans politique adaptée
  (sinon la carte MapLibre prend le relais, vérifié).
- **En-têtes** (Vercel, Cloudflare) : intégration dans un autre site interdite (`frame-ancestors 'none'`), fenêtres
  isolées (`Cross-Origin-Opener-Policy`), caméra, micro, paiement, USB et suivi publicitaire désactivés ;
  sur GitHub Pages (pas d'en-têtes possibles), la page refuse de s'afficher dans le cadre d'un autre site.
- **Publication** : actions GitHub épinglées sur une version exacte (empreinte), `wrangler` épinglé, jeton GitHub non
  conservé après la copie du dépôt ; 0 dépendance vulnérable (`npm audit`) ; aucun secret dans le dépôt ni son historique.
- **Vérifications automatiques en ligne** (`verifications.yml`, à chaque modification et chaque lundi) : en plus des
  droits d'un visiteur, `check-live.mjs` contrôle les sites publiés (aucune clé secrète dans les pages et scripts,
  CSP active, en-têtes de sécurité).
- Déjà solides (vérifiés) : RLS sur toutes les tables, fonctions privilégiées isolées (`search_path` vide, droits
  explicites), stockage limité à son dossier (types et tailles imposés), garde-fous des fiches, avis et stories, aucune
  donnée d'utilisateur insérée comme HTML dans les pages (51 gabarits fixes, textes ajoutés en texte brut).

**Clés API** (inventaire) :
| Clé | Où | Risque |
| --- | --- | --- |
| Supabase *publishable* `sb_publishable_W-2G…` | site, workflows | publique par nature : ne donne que ce que la RLS autorise (234 scénarios + contrôle en ligne) |
| Supabase *secret* | uniquement dans Supabase (fonctions serveur) | jamais dans le dépôt ni les pages (vérifié, historique compris) |
| Anciennes clés `anon` / `service_role` (JWT) | Supabase, plus utilisées par le site | à désactiver (voir ci-dessous) |
| Identifiant client Google `87416467106-…` | site | public par nature ; protégé par les origines autorisées (Google Cloud) et la vérification du jeton par Supabase |
| Secret du client Google | uniquement dans Supabase | jamais dans le dépôt |
| Clés VAPID (alertes) | table `push_config` | privée illisible (aucune règle d'accès) ; la clé publique est donnée aux navigateurs, c'est normal |
| Jetons Cloudflare | secrets GitHub | jamais affichés par les workflows |

### Inscription des clients sans code (25 octobre 2026, migration `20261028090000_client_signup.sql`, fonction `client-signup`)
- Seuls les **restaurateurs** reçoivent un code par e-mail. Un client crée son compte sans code ; son adresse est
  vérifiée autrement, en trois temps :
  1. faute de frappe d'une messagerie connue repérée en direct (« lea@gmial.com » → « Vouliez-vous dire lea@gmail.com ? ») ;
  2. le serveur vérifie que le **domaine reçoit des e-mails** (enregistrements DNS : « flashmiam-introuvable.fr » ou un
     domaine qui refuse tout courrier sont refusés) — seul le domaine est transmis au service DNS (Cloudflare 1.1.1.1) ;
  3. écran **« C'est bien votre adresse ? »** : l'adresse en grand, domaine mis en avant, « Oui, c'est la bonne » /
     « Non, je la corrige ».
- La fonction serveur revérifie tout (adresse, mot de passe : mêmes règles que le site, prénom, sexe, âge ≥ 15 ans),
  crée le compte **toujours comme client** (impossible de créer un restaurateur ou un administrateur par ce chemin)
  et déjà confirmé ; le site se connecte ensuite avec le mot de passe choisi. « Confirm email » reste activé dans
  Supabase : l'inscription directe par l'API publique demande toujours un code.
- Contre les faux comptes en masse : 30 inscriptions par heure au plus depuis une même connexion (assez pour une salle
  de cours derrière le wifi du campus), 500 par heure au total ; adresse IP enregistrée sous forme d'empreinte
  seulement (HMAC), effacée au bout de 2 jours. À ajouter avant l'ouverture au public : CAPTCHA (Turnstile).
- Tests : 13 scénarios de la fonction, 9 de la base (plafond illisible et impossible à contourner), 18 de bout en bout.
  Vérifié en ligne : vrai DNS (domaine inexistant refusé, « univ-nantes.fr » accepté), trois adresses IP inventées
  (X-Forwarded-For) comptées comme une seule connexion, deux réseaux différents comptés séparément.

### Paiement des abonnements par Whop (26 octobre 2026, migration `20261029090000_whop_billing.sql`, fonctions `whop-billing`, `whop-webhook`)
- Trois formules (Essentiel 29 € HT, Premium 79 € HT, au mois ou à l'année ; Sur devis par e-mail). Paiement par carte
  sur la page de **Whop** : aucune donnée de carte ne passe par FlashMiam. Mode démonstration tant que
  `billing_settings.whop_live` est faux (paiement Whop pas encore configuré).
- Personne ne peut se déclarer abonné : l'abonnement Whop est écrit **par le serveur uniquement**, d'après Whop ; une fois
  le paiement ouvert, la base refuse aussi l'abonnement de démonstration.
- Notifications Whop : signature HMAC vérifiée (norme « Standard Webhooks », secret `WHOP_WEBHOOK_SECRET`), horodatage à
  5 minutes près, notification déjà traitée ignorée, puis **l'abonnement est relu directement chez Whop** (le contenu de
  la notification n'est jamais cru tel quel ; des notifications dans le désordre ne remettent pas un ancien état).
  Tarif inconnu, autre compte Whop, restaurateur introuvable : ignorés. La fin d'un ancien abonnement ne coupe pas le nouveau.
- Paiement : formule et période vérifiées par le serveur, adresse de retour limitée aux pages du site, restaurateur
  vérifié (SIRET, justificatifs, attestation), pas de second abonnement en cours.
- Résiliation en un clic : **toujours à l'échéance** (`cancel_at_period_end`), jamais de coupure immédiate ; reprise
  possible jusque-là. Abonnement terminé → la base retire la fiche de la carte (brouillon). Paiement refusé → fiche
  maintenue pendant que Whop réessaie, bandeau d'alerte dans l'espace restaurateur.
- Suppression du compte : renouvellement Whop arrêté d'abord ; si Whop ne répond pas, rien n'est supprimé.
- Secrets (`WHOP_API_KEY`, `WHOP_WEBHOOK_SECRET`) : uniquement dans Supabase › Edge Functions › Secrets.
- Tests : 18 scénarios de la base, 24 des fonctions (dont une signature produite par la bibliothèque officielle), 54 de
  bout en bout (faux Whop : page de paiement, notifications signées, résiliation, paiement refusé, fin, suppression).

### Carte de fidélité, version 2 (2 décembre 2026, migration `20261203090000_loyalty_program.sql`, fonction `loyalty-mail`) — **pas encore appliquée en ligne**
- Option payante (`merchant_addons`, tarif Whop `fidelite`) : écrite par le serveur d'après Whop ; le restaurateur ne
  peut l'activer lui-même qu'en mode démonstration, et seulement sur sa fiche. `merchants.loyalty_active` est calculé
  par la base (option active, carte valide, pas en pause) : impossible de le forcer.
- Réglages de la carte (`merchants.loyalty_card`) vérifiés par la base (`is_valid_loyalty_card` : réglages connus
  seulement, 1 à 4 paliers croissants, plafonds de points, icônes et couleurs dans une liste, textes bornés).
- Compteurs tenus par la base seulement, au scan du QR code de visite (`redeem_visit_pass`, `loyalty_add_purchase`
  une fois par passage et 1 000 € au plus, `use_loyalty_reward` une fois par récompense), par un restaurateur ou un
  équipier de cette fiche, dans les 30 minutes. Le client ne peut rien s'ajouter.
- Le restaurateur ne voit que des **totaux** (`my_loyalty_stats`), jamais la carte d'un client.
- Relances : file `loyalty_mails` illisible (serveur uniquement), prise par `claim_loyalty_mails` (rôle serveur),
  fonction `loyalty-mail` appelée par `pg_cron` avec le jeton `x-cron-token`. E-mail seulement si le client l'accepte
  (réglage par restaurant et réglage général) ; lien de désinscription en un clic sans connexion (jeton aléatoire
  `profiles.email_token`, en-tête `List-Unsubscribe`). Journal effacé après 180 jours, récompenses utilisées ou
  expirées après 13 mois.
- Tests : 480 scénarios de la base (dont 52 pour la fidélité), 94 des fonctions.
- **À faire avant de l'activer en ligne** : appliquer la migration, déployer `loyalty-mail`, choisir le service
  d'e-mails (Brevo ou Resend) et le nommer dans la politique de confidentialité, faire valider la base légale des
  e-mails (intérêt légitime, avec opposition en un clic).

### Case « 15 ans et conditions » obligatoire (29 octobre 2026, migration `20261101090000_terms_acceptance.sql`, fonction `client-signup` version 2)
- Sur les trois inscriptions (client par e-mail, Google, restaurateur) ; sans elle, `client-signup` refuse le compte
  (vérifié aussi côté serveur, pas seulement dans la page) et le bouton Google reste verrouillé.
- Preuve gardée : `profiles.terms_accepted_at` (date posée par la base) et `terms_version`. Compte Google :
  `accept_terms(version)`, réservée aux personnes connectées, ne modifie que leur propre profil.
- Adresse tapée à la place du GPS : envoyée seulement à la Géoplateforme de l'IGN, gardée en mémoire le temps de la
  visite, jamais enregistrée.

### Connexion avec Google (clients)
- Prototype : bouton Google (Google Identity Services) affiché dès que `CONFIG.googleClientId` est renseigné.
  Le jeton Google est vérifié par Supabase Auth (`signInWithIdToken`), signature comprise.
- Un restaurateur ne peut pas se connecter avec Google (compte vérifié par SIRET et mot de passe).

### Fonction serveur `verify-siret` (Supabase Edge Function, déployée — version 5)
- Vérifie : restaurateur connecté, clé de contrôle du SIRET, existence dans le répertoire Sirene,
  établissement en activité, code NAF de restauration, SIRET pas déjà utilisé par un autre compte.
- Crée ensuite la fiche en brouillon et enregistre le SIRET vérifié.
- La clé secrète est fournie par Supabase à la fonction : elle n'est écrite dans aucun fichier.

### Vérifications automatiques (GitHub Actions, `verifications.yml`)
- Depuis Internet, comme un visiteur, sur le vrai projet : SIRET, profils, e-mails et mots de passe inaccessibles ;
  la fonction refuse les appels sans session ou avec une fausse identité ; contrôle Sirene réussi sur un vrai
  restaurant yonnais (« L'Incontournable Vendéen », NAF 56.10A, adresse dans la zone).
- Tourne aussi chaque lundi, ce qui garde le projet Supabase actif (pause après 7 jours sans activité en gratuit).

### Hébergement
- Publication automatique sur **Cloudflare Pages** prête (`cloudflare.yml`) → https://roche-street-food.pages.dev ;
  elle construit le site mais ne publie pas tant que l'accès Cloudflare n'est pas fourni (voir ci-dessous).
- **Vercel** (hébergeur choisi) prêt : `vercel.json` à la racine (site complet + application sous `/app/`) + `web/.env.production`
  (valeurs publiques uniquement). L'offre gratuite Hobby est **non commerciale** : OK pendant la phase de test,
  à remplacer (Vercel Pro ou Cloudflare) quand les abonnements des restaurateurs deviendront payants.
  La fonction `verify-siret` (déployée) accepte l'adresse `https://pwa-nantes.vercel.app`.
- En-têtes de sécurité (`public/_headers` pour Cloudflare, `vercel.json` pour Vercel) : HTTPS forcé, pas d'intégration dans une page tierce,
  localisation réservée au site.
- En attendant, l'application est en ligne sur https://evanbisa.github.io/pwa-nantes/app/
  (le prototype reste sur https://evanbisa.github.io/pwa-nantes/).

## Mise en ligne : où on en est

### ✅ Fait (21 octobre 2026)
- **Vercel** : projet `pwa-nantes` → https://pwa-nantes.vercel.app (site complet ; application Next.js sous `/app/`).
- **Google** (projet Google Cloud « FlashMiam », compte flashmiampro@gmail.com) : écran de consentement « FlashMiam »
  publié, sans logo (évite la vérification de marque) ; client OAuth « FlashMiam - Site web », ID client
  `87416467106-adp7ojfn62mmkr1pmaa0mpna86drug86.apps.googleusercontent.com` (public) ajouté au site.
  Fournisseur Google activé dans Supabase (le code secret n'est enregistré que dans Supabase).
- Pages `confidentialite.html` et `conditions.html` (contact : flashmiampro@gmail.com).

### ⏳ Reste à faire
- **Domaine `flashmiam.fr` (14 novembre 2026)** : adresse principale du site (Vercel ; `flashmiam.com` et
  `www.flashmiam.fr` y renvoient, `www.flashmiam.com` ne répond pas encore). Les fonctions serveur l'acceptent déjà (CORS).
  **Connexion Google cassée sur ce domaine** tant qu'il manque dans le client OAuth : Google renvoie une erreur 403 sur
  son bouton. À faire : Google Cloud › Identifiants › client « FlashMiam - Site web » › *Origines JavaScript
  autorisées* : `https://flashmiam.fr`, `https://www.flashmiam.fr`, `https://flashmiam.com`. Puis Supabase ›
  *URL Configuration* : *Site URL* `https://flashmiam.fr`, *Redirect URLs* `https://flashmiam.fr/**` et
  `https://flashmiam.com/**` en plus des adresses ci-dessous. Domaines à ajouter aussi au widget Turnstile.
  ✅ Origines ajoutées le 14 novembre 2026. Puis erreur Supabase « Passed nonce and nonce in id_token should either
  both exist or not » (Google ajoute parfois un nonce au jeton, FedCM) : le site tire désormais son propre nonce, le
  donne haché à Google et en clair à Supabase (`index.html` › `GoogleAuth`, `web/components/signup/GoogleSignup.tsx`).
- **Pages juridiques** (`/app/legal/` : mentions légales, CGU, CGV, confidentialité ; anciennes adresses
  `conditions.html` et `confidentialite.html` redirigées). **Vérifié le 25 novembre 2026** : aucune mention « à
  compléter », aucun crochet ni champ vide sur les 4 pages publiées ; une information absente (`null` dans
  `web/lib/legal/site.ts`) n'est simplement pas affichée. **À compléter à la création de l'entreprise** (un seul fichier,
  `web/lib/legal/site.ts`, puis tout se met à jour) :
  - forme juridique (micro-entreprise, SAS…), capital social, adresse du siège, SIREN, SIRET, immatriculation (RNE/RCS),
    numéro de TVA intracommunautaire ;
  - mention de TVA des abonnements (ex. « TVA non applicable, article 293 B du CGI » en micro-entreprise) ;
  - téléphone de contact (facultatif) ;
  - tribunal compétent entre professionnels (CGV) et médiateur de la consommation (nom + site, obligatoire pour les
    clients consommateurs) ;
  - date d'ouverture des abonnements payants (`cgvEffectiveDate`) et prix des formules (affichés à la souscription) ;
  - vérifier la raison sociale de Whop (`paymentProvider`) et qui émet les factures ; boîte `contact@flashmiam.fr`
    réellement reçue (sinon changer `email`) ;
  - puis changer `updated` (date de mise à jour) et faire relire par un juriste avant le lancement commercial.
- **Paiement Whop** (voir `web/README.md`, « Paiement des abonnements ») : créer les 4 tarifs, la clé d'API et le webhook
  sur Whop ; secrets `WHOP_API_KEY` et `WHOP_WEBHOOK_SECRET` dans Supabase ; me transmettre les identifiants `plan_…` et
  `biz_…` (publics) : je les enregistre et j'ouvre le paiement.
- **Sécurité (24 octobre 2026), à faire dans Supabase** :
  - *Project Settings › API Keys* : désactiver les **anciennes clés** (`anon`, `service_role`), plus utilisées par le site.
    La `service_role` ancienne ne peut pas être changée seule et reste valable jusqu'en 2107 : mieux vaut la couper.
    Dis-moi quand c'est fait : je vérifie tout de suite que le site et les fonctions marchent (réactivable en un clic).
  - *Authentication › Providers › Email* : longueur minimale 8 et caractères requis « minuscules, majuscules, chiffres
    et symboles » (le site l'impose déjà, la base le ferait aussi) ; **Email OTP Expiration** : 900 s (15 min) au lieu de 1 h ;
    vérifier que **Confirm email** est bien activé (c'est le réglage par défaut).
  - Protection contre les mots de passe divulgués (HaveIBeenPwned) : offre Pro de Supabase uniquement.
  - *Authentication › Rate Limits* : vérifier les limites par adresse IP (connexions, inscriptions, vérifications de
    code) ; *Authentication › Sessions* (ou JWT) : durée du jeton d'accès à 3600 s (1 h, la valeur par défaut).
- **Anti-robots Cloudflare Turnstile (gratuit), avant l'ouverture au public** — tout est prêt dans le site, l'application
  et la fonction `client-signup` ; l'ordre compte :
  1. Cloudflare › *Turnstile* › *Add widget* : nom « FlashMiam », domaines `pwa-nantes.vercel.app`, `evanbisa.github.io`,
     `roche-street-food.pages.dev`, mode **Managed** ; me donner la **clé de site** (publique) : je l'ajoute au site
     (`turnstileSiteKey`) et à l'application (`NEXT_PUBLIC_TURNSTILE_SITE_KEY`) et je publie ;
  2. une fois publié : la **clé secrète** dans Supabase › *Authentication › Attack Protection* (CAPTCHA, fournisseur
     Turnstile) **et** dans *Edge Functions › Secrets* sous le nom `TURNSTILE_SECRET_KEY` (jamais ailleurs).
- **Sauvegarde automatique** : 3 étapes, une seule fois (`web/supabase/backup/README.md`) : mot de passe du rôle de
  sauvegarde (`select private.rotate_backup_password();` dans le SQL Editor), puis secrets GitHub `SUPABASE_DB_URL` et
  `BACKUP_PASSPHRASE` (phrase de passe gardée dans un gestionnaire de mots de passe). Option payante : offre Pro de
  Supabase (25 $/mois) pour des sauvegardes gérées par Supabase en plus.
- **Confirmation par e-mail des clients** : une fois Resend (ou un autre SMTP) réglé dans Supabase, me dire de
  l'activer (`app_settings.client_email_confirmation`) : l'inscription d'un client demandera alors le code reçu.
- ✅ **Vérification des restaurateurs (21 novembre 2026, choix A)** : une fiche complète, abonnée, avec SIRET vérifié et
  justificatifs déposés passe en « awaiting_review » (invisible) jusqu'à ce que l'équipe relise le Kbis :
  `team_review_queue()` (fiches à vérifier) et `team_review_merchant(fiche, valider, motif)` (refus = brouillon + motif
  montré au restaurateur). Le restaurateur ne peut ni se valider ni effacer le motif (colonnes protégées). Testé en
  ligne dans une transaction annulée. Migrations `20261121100000_awaiting_review_status.sql` et
  `20261121100100_merchant_review.sql`. Reste : les boutons « Valider / Refuser » dans le tableau de bord de l'équipe.
- **E-mails des restaurateurs et « mot de passe oublié »** (les clients s'inscrivent sans code depuis le 25 octobre 2026) :
  - Sans serveur SMTP, Supabase **n'écrit qu'aux membres de l'équipe du projet** (erreur `email_address_not_authorized`,
    aucun compte créé) et au plus 2 e-mails par heure : un restaurateur ordinaire ne reçoit pas son code, et personne
    ne peut récupérer un mot de passe oublié. Le site affiche alors un message clair au lieu de l'erreur brute.
  - **À faire** : SMTP avec Gmail (gratuit, environ 500 e-mails par jour) :
    1. sur le compte Google flashmiampro@gmail.com, activer la validation en deux étapes, puis créer un
       **mot de passe d'application** (https://myaccount.google.com/apppasswords, nom « Supabase ») ;
    2. https://supabase.com/dashboard/project/fnypgfyxbyaqrnklhjxc/auth/smtp → *Enable Custom SMTP* : expéditeur
       `flashmiampro@gmail.com`, nom `FlashMiam`, hôte `smtp.gmail.com`, port `465`, identifiant
       `flashmiampro@gmail.com`, mot de passe = le mot de passe d'application (à coller seulement là, jamais ailleurs) ;
    3. https://supabase.com/dashboard/project/fnypgfyxbyaqrnklhjxc/auth/rate-limits : passer l'envoi d'e-mails de
       30 à 100 par heure (30 par heure est imposé juste après l'activation).
    Plus tard, avec un nom de domaine (ex. flashmiam.fr) : Brevo ou Resend, pour des e-mails qui arrivent plus sûrement.
  - *Emails › Templates* « Confirm signup », « Magic link » et « Reset password » : le site demande un **code à 6 chiffres** ;
    ajouter `{{ .Token }}` dans le texte des modèles (les modèles par défaut ne contiennent qu'un lien).
- Supabase › *Authentication › URL Configuration* (n'a pas fonctionné la première fois, à refaire ensemble) :
  *Site URL* `https://pwa-nantes.vercel.app` ; *Redirect URLs* `https://pwa-nantes.vercel.app/**`,
  `https://evanbisa.github.io/pwa-nantes/**`, `http://localhost:3000/**`.
- Avant les premiers abonnements payants : statut (auto-entrepreneur ou société), page « Mentions légales »,
  passage à Vercel Pro ou à Cloudflare Pages (offre Hobby de Vercel = usage non commercial).

### Autre hébergeur possible : Cloudflare Pages (gratuit, usage commercial autorisé)
Workflow `cloudflare.yml` prêt : créer un compte, un jeton « Cloudflare Pages : Edit », puis ajouter les secrets
GitHub `CLOUDFLARE_API_TOKEN` et `CLOUDFLARE_ACCOUNT_ID`.

## Ensuite (prévu)
- Détail des avantages de chaque formule (Essentiel, Premium).
- Modération des avis signalés (pour l'instant : tableau de bord Supabase, table `reviews`, colonne `reported_at`).
- Application Next.js (`/app/`) : reprendre les écrans du site, désormais reliés à Supabase.
