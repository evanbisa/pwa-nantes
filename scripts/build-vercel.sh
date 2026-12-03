#!/bin/sh
# Construction du site pour Vercel (même contenu que GitHub Pages) :
#   /      → site complet (index.html)
#   /app/  → nouvelle application Next.js (dossier web/, export statique)
set -e
node scripts/check-ids.mjs index.html   # un identifiant en double casse un formulaire sans erreur visible
cd web
npm run lint
NEXT_PUBLIC_BASE_PATH=/app npm run build   # inclut la vérification des types
cd ..
rm -rf dist
mkdir -p dist
cp index.html confidentialite.html conditions.html sw.js icon-192.png icon-512.png icon-1024.png icon-maskable-192.png icon-maskable-512.png icon-maskable-1024.png apple-touch-icon.png favicon.ico favicon-96.png og-image.jpg manifest.webmanifest qr-worker.js mesure.js dist/
# Réglages de publication (variable MAP_STYLE : style de la carte), puis politique de sécurité du contenu (CSP)
# recalculée sur les pages publiées : toujours à jour
node scripts/config.mjs dist/index.html
node scripts/minify.mjs dist/index.html   # page allégée (esbuild) : environ 25 % de moins à télécharger
node scripts/csp.mjs dist/index.html dist/confidentialite.html dist/conditions.html
cp -r vendor dist/   # bibliothèque Supabase (servie par le site lui-même)
# Badges officiels « Ajouter à Apple Wallet / Google Wallet », s'ils ont été déposés (voir assets/wallet/README.md)
if ls assets/wallet/*.svg >/dev/null 2>&1; then mkdir -p dist/assets/wallet && cp assets/wallet/*.svg dist/assets/wallet/; fi
cp -r simulateur dist/   # simulateur de téléphone (/simulateur/) : le site dans un cadre à la taille d'un écran
cp -r web/out dist/app
# Référencement : adresse principale (SITE_URL) dans les balises de partage, robots.txt, sitemap.xml, page 404
node scripts/seo.mjs dist
# Une page par restaurant en ligne (Google, aperçus des liens partagés) et le plan du site à jour
node scripts/restaurant-pages.mjs dist
# Version publiée (numéro du commit, fourni par Vercel) : les vérifications en ligne attendent qu'elle soit arrivée
printf '%s\n' "${VERCEL_GIT_COMMIT_SHA:-${GITHUB_SHA:-}}" > dist/version.txt
