# Badges « Ajouter au Wallet »

Apple et Google demandent d'utiliser **leurs badges officiels** pour le bouton d'ajout d'une carte au Wallet,
sans les modifier. Leur licence doit être acceptée par vous : ils ne sont donc pas fournis ici.

Déposez dans ce dossier, en SVG et en français :

| Fichier | Où le trouver |
| --- | --- |
| `apple-wallet-fr.svg` | Apple : « Add to Apple Wallet Guidelines » (developer.apple.com/wallet/add-to-apple-wallet-guidelines), badge FR noir |
| `google-wallet-fr.svg` | Google : « Brand guidelines » de Google Wallet (developers.google.com/wallet/generic/resources/brand-guidelines), badge « Ajouter à Google Wallet » FR |

Une fois les fichiers déposés et publiés, l'appli les affiche à la place de ses boutons de secours (noirs, sans
logo). Tant qu'ils manquent, les boutons de secours s'affichent : déposez les badges **avant** d'ouvrir le Wallet
(colonnes `apple_on` / `google_on` de la table `wallet_settings`, voir le README de `web/`).

La mise en ligne (Vercel et GitHub Pages) copie automatiquement les fichiers `.svg` de ce dossier.
