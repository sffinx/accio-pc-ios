# Composants tiers

Accio PC (appli iPhone et iPad) est sous l'avis « Tous droits réservés » de `LICENSE.txt`. Les
composants ci-dessous gardent leur propre licence ; leurs mentions sont conservées.

| Composant | Rôle | Licence | Mentions |
|---|---|---|---|
| Punktfunk, © 2026 unom - Enrico Bühler | moteur de session | MIT | `BuildScripts/Punktfunk/LICENSE-MIT`, `NOTICE.md` |
| Dépendances Rust de Punktfunk et du code manuel | moteur, association | MIT, Apache-2.0 ou équivalentes | contrôlées par `BuildScripts/verifier-licences.py` |
| Pont Tailscale (Go) et ses dépendances | réseau privé intégré | BSD-3-Clause et équivalentes | `libs/tsbridge/src/go.sum`, contrôlées par `verifier-licences.py` |
| OpenSSL 3.5 | TLS du moteur | Apache-2.0 | paquet `BuildScripts/OpenSSL` |
| X1Kit, © 2019 Adrian Carpenter | souris Citrix X1 | MIT | `X1Kit/LICENSE.md` |

Les identifiants techniques hérités (identifiant de l'appli, clés des réglages, nom de la base)
sont gardés pour que les mises à jour conservent les données de l'appli installée.
