Tu es un ingénieur spécialiste du streaming vidéo à faible latence (VideoToolbox, AVSampleBufferDisplayLayer, Metal, NVENC/AMF/QSV, contrôle de débit, réseau temps réel). Tu as accès aux dépôts GitHub `sffinx/accio-pc-ios` et `sffinx/accio-pc-compagnon`, ainsi qu'au dépôt public `punktfunk/punktfunk`.

## Objectif

Rendre l'image d'Accio PC sur iPhone aussi fluide et stable qu'avant la réécriture du client, puis meilleure : nette, sans saccade, sans clignotement, avec une latence basse et une consommation (batterie, données, CPU, GPU) aussi faible que possible. La solution doit s'adapter seule à toutes les machines : tout iPhone et iPad (60 ou 120 Hz, puce A12 ou plus récente), toute carte NVIDIA, AMD ou Intel, Wi-Fi comme 5G. Elle ne doit jamais être réglée pour un seul appareil.

## Commence par lire

1. `accio-pc-ios`, branche `enquete-fluidite` : `docs/enquete-fluidite/README.md` (symptômes, mesures, ce qui a déjà échoué, pistes) et les diagnostics de `docs/enquete-fluidite/diagnostics/`.
2. Les `AGENTS.md` des deux dépôts : ce sont les règles du projet, à respecter.
3. Le code d'affichage actuel `AccioPC/Stream/AccioRenduVideo.m` et `AccioConnexion.m`, puis l'ancien affichage stable (`git show 4d872d9:Limelight/Stream/VideoDecoderRenderer.m`).
4. Le client Apple de Punktfunk (`clients/apple/Sources/PunktfunkKit/Video/`). Sur le même moteur, il est fluide.

## Méthode

- Trouve la cause racine avec des preuves tirées du code et des diagnostics, pas une supposition. Pour chaque cause, cite les fichiers et les lignes, et explique comment elle produit le symptôme mesuré : `disp_fps` 77 pour `rx_fps` 123, accrocs, `picture_stuck`, qualité qui varie.
- Vérifie aussi que la mesure `disp_fps` est juste avant de t'appuyer dessus.
- Compare l'approche de la concurrence (client Punktfunk, Moonlight, Parsec, Chrome Remote Desktop, Steam Link, et ce que tu trouves de mieux) sur ces points : décodage et présentation, rythme d'affichage, file d'images, gestion des pertes et des images clés, débit adaptatif, qualité du texte. Retiens le meilleur de chacune, en citant tes sources.
- Corrige à la source. Côté iPhone, modifie l'appli. Côté PC, modifie `moteur-natif/accio.patch` du compagnon, en régénérant `source.json` comme décrit dans `moteur-natif/`. Pas de rustine qui masque le symptôme, pas de repli silencieux.
- Ajoute ou corrige les mesures du diagnostic qui prouveront le résultat.

## Livrables

1. Une note `docs/enquete-fluidite/ANALYSE.md` en français : causes prouvées, comparaison avec la concurrence et sources, choix retenus, risques.
2. Une pull request par dépôt modifié, vers `main`, avec des commits en français, sans ligne de co-auteur ni signature d'agent. Côté iPhone : une nouvelle section `0.x.y-alpha` dans `NOUVEAUTES.md`, avec le numéro qui suit la dernière section et des phrases courtes pour l'utilisateur. Ne pousse rien directement sur `main` : chaque push y publie une version.
3. Un protocole d'essai de 5 minutes pour l'utilisateur, avec les valeurs attendues dans le diagnostic : `disp_fps` proche de `rx_fps`, `disp_hitch` proche de 0, aucun `picture_stuck`, et une qualité stable après la première seconde.

Si une information te manque, comme le journal du moteur côté PC ou une mesure sur un autre appareil, dis précisément quoi demander à l'utilisateur au lieu de deviner.
