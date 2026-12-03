import { Clock, Cookie, Database, Globe, Lock, Scale, ShieldCheck, UserCheck, Users } from "lucide-react";
import { LEGAL } from "./site";
import type { LegalDoc } from "./types";

const mail = `{{${LEGAL.email}|mailto:${LEGAL.email}}}`;

/**
 * Politique de confidentialité (RGPD et loi Informatique et Libertés).
 * Les durées de conservation sont celles appliquées chaque nuit par la fonction serveur « purge »
 * (web/supabase/functions/purge/handler.ts) : à modifier ensemble.
 */
export const confidentialite: LegalDoc = {
  slug: "confidentialite",
  title: "Politique de confidentialité",
  short: "Confidentialité",
  icon: ShieldCheck,
  summary: "Quelles données nous traitons, pourquoi, combien de temps, et comment exercer vos droits.",
  updated: LEGAL.updated,
  sections: [
    {
      id: "responsable",
      title: "Responsable du traitement",
      icon: UserCheck,
      blocks: [
        `Le responsable du traitement de vos données est **${LEGAL.editorName}**${LEGAL.address ? ", " + LEGAL.address : ""} (voir les {{mentions légales|/legal/mentions-legales}}).`,
        `Pour toute question sur vos données ou pour exercer vos droits : ${mail}.`,
        "FlashMiam applique un principe simple : **ne collecter que le nécessaire**. Pas de publicité, pas de revente de données, et les restaurateurs ne voient jamais qui consulte leur fiche.",
      ],
    },
    {
      id: "donnees",
      title: "Données traitées, finalités et bases légales",
      icon: Database,
      blocks: [
        {
          rows: [
            {
              title: "Compte : prénom, adresse e-mail, mot de passe",
              detail: "Créer et sécuriser votre compte. Le mot de passe n'est jamais conservé en clair. Pour un client, l'adresse est relue et son domaine vérifié (seul le domaine, ex. « gmail.com », est contrôlé) ; un restaurateur confirme la sienne par un code.",
              basis: "Exécution du contrat (CGU)",
            },
            {
              title: "Acceptation des conditions : date et version",
              detail: "Garder la preuve que vous avez accepté les conditions d'utilisation (case cochée à l'inscription) : la date et la version des conditions acceptées.",
              basis: "Intérêt légitime (preuve de l'acceptation)",
            },
            {
              title: "Connexion avec Google : prénom, e-mail, identifiant Google",
              detail: "Créer votre compte et vous connecter sans mot de passe, si vous choisissez ce mode.",
              basis: "Exécution du contrat",
            },
            {
              title: "Sexe et année de naissance (facultatifs)",
              detail: "Réserver le service aux 15 ans et plus, et montrer aux restaurateurs le profil de leur public en totaux (« 60 % de femmes », « 18-24 ans »), seulement à partir de 5 personnes. Personne ne voit votre sexe ni votre âge.",
              basis: "Consentement, modifiable ou retirable dans Profil › Vous",
            },
            {
              title: "Position (si vous l'autorisez) ou adresse tapée à la place",
              detail: "Afficher les distances et temps de trajet. La position reste sur votre appareil : FlashMiam ne l'enregistre jamais. Si vous préférez taper une adresse, elle est seulement envoyée au service de recherche d'adresse de l'IGN pour la placer sur la carte, puis oubliée à la fermeture de la page.",
              basis: "Consentement, retirable à tout moment",
            },
            {
              title: "FlashMiam ajoutée à l'écran d'accueil : oui ou non, et la date",
              detail: "Ne plus vous proposer d'ajouter FlashMiam à l'écran d'accueil une fois que c'est fait. Noté sur votre compte quand vous ouvrez FlashMiam depuis son icône (ou si vous indiquez « C'est déjà fait »).",
              basis: "Exécution du contrat (CGU)",
            },
            {
              title: "Restaurants suivis, notifications et alertes",
              detail: "Vous prévenir des promotions et stories des restaurants suivis, des réponses à vos avis, et des messages que ces restaurants (ou ceux dont vous avez la carte de fidélité) envoient à leurs clients : une notification par jour et trois par semaine au plus par restaurant, que vous pouvez refuser dans « Réglages des notifications ». Le restaurateur ne connaît que le nombre de destinataires, jamais leur identité. Alertes sur l'appareil si vous les activez (adresse technique fournie par votre navigateur).",
              basis: "Exécution du contrat ; consentement pour les alertes",
            },
            {
              title: "Avis : note, commentaire, date, prénom et initiale",
              detail: "Partager votre expérience ; le restaurateur peut y répondre. L'identifiant de votre compte n'est jamais affiché : vos avis ne peuvent pas être reliés entre eux.",
              basis: "Consentement (vous choisissez de publier)",
            },
            {
              title: "« J'aime » sur un plat ou une story",
              detail: "Afficher le nombre de « j'aime ». Seuls des totaux sont visibles, jamais les noms.",
              basis: "Consentement (retirable en un clic)",
            },
            {
              title: "QR code de visite : restaurant, offre choisie, date et heure",
              detail: "Prouver votre passage au restaurant et vous faire profiter d'une offre : vous affichez un QR code à usage unique (il change chaque minute), le restaurateur le scanne. Il ne voit ni votre nom ni votre compte, seulement l'offre à appliquer et le numéro de votre visite chez lui ; ses statistiques ne montrent que des totaux. Côté restaurateur, l'image de la caméra est lue sur son téléphone et n'est jamais envoyée ni enregistrée.",
              basis: "Exécution du contrat (vous choisissez d'afficher le QR code)",
            },
            {
              title: "Cartes de fidélité : tampons ou points, visites, récompenses",
              detail: "Remplir votre carte chez un restaurant qui en propose une, à chaque visite validée avec votre QR code (et, pour une carte à points selon l'addition, le montant saisi par le restaurateur juste après le scan). Si le restaurant l'a choisi, vos tampons ou points sont remis à zéro après un délai sans visite ou une durée fixe : la date est affichée sur votre carte et un e-mail vous prévient avant. Le restaurateur ne voit ni votre nom ni votre adresse e-mail : seulement votre solde au moment du scan, les récompenses à vous remettre, et des totaux.",
              basis: "Exécution du contrat (vous validez votre visite)",
            },
            {
              title: "Anniversaire (facultatif) : jour et mois, sans l'année",
              detail: "Vous offrir le cadeau d'anniversaire des restaurants dont vous avez la carte et qui en proposent un : le jour venu, le cadeau arrive sur votre carte et un e-mail vous prévient. Vous l'indiquez vous-même (onglet « Fidélité » d'une fiche ou « Mes cartes de fidélité ») et pouvez le retirer à tout moment. Les restaurateurs ne le voient jamais : ils ne connaissent que le nombre de cadeaux offerts.",
              basis: "Consentement (vous choisissez de l'indiquer), retiré à tout moment",
            },
            {
              title: "E-mails de fidélité : adresse e-mail, prénom, solde de la carte",
              detail: "Vous prévenir, selon les réglages du restaurant, de l'ouverture de votre carte, qu'une récompense approche ou vous attend, que vos tampons vont être remis à zéro, de votre cadeau d'anniversaire, ou qu'il ne vous a pas vu depuis un moment. Le restaurant peut écrire lui-même le texte de ces e-mails ; FlashMiam y place votre prénom et votre solde au moment de l'envoi. Un lien dans chaque e-mail arrête ces envois en un clic ; vous pouvez aussi les couper pour tous les restaurants (« Mes cartes de fidélité ») ou pour un seul (onglet « Fidélité » de sa fiche). Le restaurateur ne reçoit jamais votre adresse.",
              basis: "Intérêt légitime (informations sur votre propre carte), opposition en un clic",
            },
            {
              title: "Carte de fidélité dans le Wallet du téléphone (Apple Wallet, Google Wallet)",
              detail: "Si vous l'ajoutez : la carte contient le nom du restaurant, votre solde, vos récompenses et un code fixe tiré au hasard (le QR code à montrer en caisse), mais ni votre nom ni votre adresse e-mail. Pour la tenir à jour, FlashMiam garde un numéro de carte et, sur iPhone, l'identifiant technique que Wallet attribue à l'appareil et son adresse d'alerte (fournie par Apple). Vous la retirez à tout moment de votre Wallet ; elle cesse de fonctionner si vous supprimez votre compte ou votre carte.",
              basis: "Exécution du contrat (vous choisissez d'ajouter la carte)",
            },
            {
              title: "Statistiques de fréquentation des fiches",
              detail: "Vues, provenance (carte, recherche, story…), menu et photos consultés, itinéraires, appels, partages, clics sur une offre ou une story. Elles fournissent aux restaurateurs des totaux ; votre compte sert seulement à ne vous compter qu'une fois.",
              basis: "Consentement (choix des cookies)",
            },
            {
              title: "Fréquentation du site",
              detail: "Une visite par appareil et par jour, le type d'appareil (iPhone, Android, ordinateur), l'ouverture depuis l'icône de l'écran d'accueil et la réponse à la proposition de l'y ajouter. L'appareil est désigné par un identifiant tiré au hasard, sans lien avec votre compte. Seule l'équipe FlashMiam voit ces totaux.",
              basis: "Consentement (choix des cookies)",
            },
            {
              title: "Détection des bugs",
              detail: "Quand une erreur technique se produit sur votre appareil (page qui plante, serveur qui ne répond pas), FlashMiam reçoit le message d'erreur, la page concernée (sans ses paramètres), le type d'appareil, le navigateur et la version du site. Aucun identifiant de compte ni d'appareil, aucun cookie ; les adresses e-mail et identifiants qui figureraient dans un message sont effacés à la réception. Seule l'équipe FlashMiam voit ces informations, pour corriger les bugs.",
              basis: "Intérêt légitime (bon fonctionnement du service)",
            },
            {
              title: "Restaurateurs : nom, téléphone, SIRET, justificatifs, fiche",
              detail: "Vérifier l'établissement (répertoire Sirene de l'INSEE), publier sa fiche, gérer l'abonnement. Les justificatifs ne sont visibles que par le restaurateur et l'équipe de vérification.",
              basis: "Exécution du contrat ; obligations légales (facturation)",
            },
            {
              title: "Restaurateurs : photos de la carte (lecture automatique)",
              detail: "Remplir la carte de la fiche à partir de photos de la carte du restaurant, si le restaurateur le choisit. Les photos sont envoyées à Anthropic pour être lues, puis oubliées : FlashMiam ne les enregistre pas. Seul le nombre de lectures est noté, pour limiter les abus.",
              basis: "Exécution du contrat (le restaurateur choisit d'envoyer ses photos)",
            },
            {
              title: "Connexions : adresse IP et navigateur de chaque session",
              detail: "Garder votre compte connecté sur vos appareils et repérer un usage anormal. Enregistrés par notre prestataire d'authentification le temps de la session ; vous êtes déconnecté après 30 jours sans utilisation, et au plus tard après 180 jours.",
              basis: "Intérêt légitime (sécurité des comptes)",
            },
            {
              title: "Inscription : empreinte de l'adresse IP",
              detail: "Limiter les créations de comptes en masse depuis une même connexion. L'adresse IP elle-même n'est jamais enregistrée, seulement une empreinte irréversible.",
              basis: "Intérêt légitime (sécurité du service)",
            },
          ],
        },
      ],
    },
    {
      id: "destinataires",
      title: "Destinataires et sous-traitants",
      icon: Users,
      blocks: [
        "Vos données ne sont ni vendues ni louées. Elles ne sont accessibles qu'à l'éditeur et aux prestataires strictement nécessaires au service, qui agissent sur ses instructions :",
        {
          list: [
            "**Supabase** : comptes, données et fichiers, hébergés à Stockholm (Union européenne) ; envoi des codes par e-mail.",
            "**Vercel** : hébergement des pages du site.",
            "**GitHub** (Microsoft) : copie de secours du site, vérifications automatiques et **sauvegardes de la base**, chiffrées avant d'être déposées (AES-256) et conservées 30 jours.",
            "**Google** : connexion avec Google, uniquement si vous l'utilisez et l'acceptez.",
            "**Cloudflare** (service DNS 1.1.1.1) : vérification que le domaine d'une adresse e-mail reçoit des e-mails ; seul le domaine est transmis.",
            "**Service d'alertes de votre navigateur** (Google, Mozilla, Apple ou Microsoft) : acheminement des alertes, chiffrées de bout en bout.",
            "**Apple** (Apple Wallet et service d'alertes APNs) et **Google** (Google Wallet), uniquement si vous ajoutez une carte de fidélité à votre Wallet : contenu de la carte (restaurant, solde, récompenses, code de la carte) et, pour Apple, l'alerte « carte modifiée », sans contenu.",
            "**INSEE** (vérification du SIRET), pour les restaurateurs, et **IGN** (recherche d'adresse et de lieux) : seule l'adresse tapée lui est transmise, par un restaurateur pour placer sa fiche ou par un client qui préfère taper une adresse plutôt qu'activer la localisation.",
            "**API Recherche d'entreprises** (État, DINUM) et **IGN** : dans « Mes lieux », le nom tapé pour retrouver votre école ou votre entreprise leur est transmis pour la recherche. Le lieu choisi reste sur votre appareil : FlashMiam ne le reçoit pas.",
            "**Service d'envoi d'e-mails** ([À_COMPLÉTER] : Brevo, en France, ou Resend, aux États-Unis) : envoi des e-mails de fidélité ; seuls votre adresse, votre prénom et le contenu de l'e-mail lui sont transmis.",
            "**Whop** : paiement de l'abonnement des restaurateurs (page de paiement, moyen de paiement, reçus), dès l'ouverture des abonnements payants. Les données de carte ne transitent que par Whop et ses prestataires de paiement ; FlashMiam ne reçoit que l'état de l'abonnement (formule, échéance, résiliation).",
            "**OpenFreeMap / OpenStreetMap** : fond de carte, chargé sans cookie.",
            "**Anthropic** (Claude) : lecture des photos de carte envoyées par un restaurateur qui choisit de remplir sa carte ainsi ; les photos ne servent qu'à cette lecture et ne sont pas utilisées pour entraîner ses modèles.",
          ],
        },
        "Les fiches publiées (avec leurs photos, stories et promotions) et les avis sont publics par nature.",
      ],
    },
    {
      id: "transferts",
      title: "Transferts hors de l'Union européenne",
      icon: Globe,
      blocks: [
        "Les données des comptes sont conservées dans l'Union européenne. Certains prestataires (Vercel, GitHub, Google, Apple, Cloudflare, Whop, Anthropic) sont établis aux États-Unis : les transferts éventuels sont encadrés par le cadre de protection des données UE–États-Unis (Data Privacy Framework) auquel ils adhèrent, ou par les clauses contractuelles types de la Commission européenne.",
      ],
    },
    {
      id: "durees",
      title: "Durées de conservation",
      icon: Clock,
      blocks: [
        {
          callout: "Ces durées sont **appliquées automatiquement** : un ménage efface chaque nuit tout ce qui les a dépassées.",
          tone: "info",
        },
        {
          rows: [
            { title: "Notifications", detail: "60 jours au maximum." },
            { title: "Statistiques liées à une personne", detail: "90 jours au maximum (fiche consultée, provenance, action, story vue, offre ouverte)." },
            { title: "Totaux quotidiens des restaurants", detail: "6 mois ; ils ne contiennent aucune donnée personnelle." },
            { title: "Stories", detail: "Publiques pendant la durée choisie par le restaurateur (1 heure à 1 semaine), puis visibles par leur seul restaurateur ; supprimées avec leur photo 30 jours après leur fin." },
            { title: "Fréquentation du site (identifiant d'appareil tiré au hasard)", detail: "13 mois." },
            { title: "Rapports de bugs (sans identifiant)", detail: "90 jours." },
            { title: "Décisions de modération des avis (avis supprimé ou gardé, par qui)", detail: "13 mois." },
            { title: "Paiements des abonnements (montant, date, formule)", detail: "10 ans (obligation comptable), même après la suppression du compte." },
            { title: "QR codes de visite", detail: "Valables 75 secondes, effacés au bout d'un jour." },
            { title: "Visites validées au restaurant (QR code)", detail: "13 mois." },
            { title: "Cartes de fidélité", detail: "Récompenses utilisées ou expirées : 13 mois. Carte sans visite depuis 2 ans (et sans récompense à utiliser) : supprimée. Journal des e-mails de fidélité : 180 jours." },
            { title: "Carte ajoutée au Wallet (numéro, code, appareil iPhone)", detail: "Tant que la carte de fidélité existe ; l'appareil est effacé dès que plus aucune carte FlashMiam n'y est enregistrée." },
            { title: "Messages des restaurants (notifications personnalisées)", detail: "Côté restaurateur : 13 mois. Côté client : comme les autres notifications (60 jours au maximum)." },
            { title: "Tentatives d'inscription (empreinte IP)", detail: "2 jours." },
            { title: "Sessions de connexion (adresse IP, navigateur)", detail: "30 jours sans utilisation, 180 jours au plus : la session est alors fermée." },
            { title: "Compte dont l'adresse n'a jamais été confirmée (code jamais saisi)", detail: "Supprimé 7 jours après l'inscription." },
            { title: "Notifications de paiement reçues de Whop", detail: "30 jours (identifiant et type seulement)." },
            { title: "Photos de la carte (lecture automatique)", detail: "Jamais enregistrées par FlashMiam ; seul le nombre de lectures est gardé, 30 jours." },
            { title: "Compte, fiche, avis, « j'aime », preuve d'acceptation des conditions", detail: "Jusqu'à leur suppression par vous, ou la suppression du compte." },
            { title: "Alertes sur l'appareil", detail: "Jusqu'à leur désactivation, la déconnexion ou la suppression du compte." },
            { title: "Factures des restaurateurs", detail: "10 ans (obligation comptable)." },
            { title: "Sauvegardes chiffrées de la base", detail: "30 jours, puis effacées automatiquement : une donnée supprimée disparaît aussi des sauvegardes au plus tard 30 jours après. Une restauration ne fait jamais revenir les données d'un compte supprimé entre-temps." },
          ],
        },
      ],
    },
    {
      id: "securite",
      title: "Sécurité",
      icon: Lock,
      blocks: [
        "Connexions chiffrées (HTTPS), mots de passe conservés sous forme d'empreinte, règles d'accès en base de données (chacun n'accède qu'à ses propres données), protection contre l'injection de scripts, vérifications automatiques régulières, sauvegarde chiffrée chaque nuit (vérifiée par une restauration d'essai) et suppression complète des fichiers à la suppression d'un compte.",
      ],
    },
    {
      id: "droits",
      title: "Vos droits",
      icon: Scale,
      blocks: [
        "Vous disposez à tout moment des droits suivants sur vos données :",
        {
          list: [
            "**Accès** et **rectification** : vos informations sont visibles et modifiables dans votre profil ;",
            "**Suppression en un clic** : le bouton « Supprimer mon compte » de votre profil efface immédiatement votre compte et tout ce qui lui est lié (fiche, photos, avis, abonnements, statistiques) ;",
            "**Retrait du consentement** (cookies de statistiques, sexe et âge, localisation, alertes), sans effet sur les traitements passés ;",
            "**Opposition**, **limitation** et **portabilité** de vos données ;",
            "**Directives** sur le sort de vos données après votre décès.",
          ],
        },
        `Pour toute demande qui ne peut pas être faite depuis le profil, écrivez à ${mail} ; une réponse vous est apportée dans un délai d'**un mois**. Une preuve d'identité peut être demandée en cas de doute raisonnable.`,
        "Si vous estimez que vos droits ne sont pas respectés, vous pouvez introduire une réclamation auprès de la **CNIL** ({{cnil.fr|https://www.cnil.fr}}).",
        "FlashMiam est réservé aux personnes de 15 ans et plus.",
      ],
    },
    {
      id: "cookies",
      title: "Cookies et stockage local",
      icon: Cookie,
      blocks: [
        "À votre première visite, FlashMiam vous demande votre choix. **Refuser est aussi simple qu'accepter**, et le site fonctionne dans les deux cas. Vous pouvez changer d'avis à tout moment depuis Profil › Cookies ; votre choix est conservé 6 mois, puis redemandé.",
        {
          rows: [
            {
              title: "Indispensables (sans consentement)",
              detail: "Stockage local du navigateur pour la session de connexion, vos préférences (thème, localisation, alertes), votre choix de cookies et une copie des fiches publiques (3 jours au plus) pour afficher la carte même hors connexion.",
              basis: "Toujours actifs",
            },
            {
              title: "Statistiques de fréquentation",
              detail: "Vos visites et actions sur les fiches sont comptées pour fournir des totaux aux restaurateurs, et vos visites du site pour les totaux de l'équipe FlashMiam (identifiant d'appareil tiré au hasard, gardé dans votre navigateur). Sans accord, rien n'est envoyé.",
              basis: "Avec votre accord",
            },
            {
              title: "Services Google (préférence de connexion)",
              detail: "Les boutons « S'inscrire avec Google » et « Se connecter avec Google » chargent un script de Google, qui peut déposer ses propres cookies. Sans accord, il n'est pas chargé : vous donnez cet accord dans le bandeau des cookies, ou en touchant vous-même « S'inscrire avec Google » (ce que le bouton rappelle).",
              basis: "Avec votre accord",
            },
          ],
        },
        "Aucun cookie publicitaire n'est utilisé. Les polices et la bibliothèque de carte sont servies par FlashMiam lui-même.",
      ],
    },
  ],
};
