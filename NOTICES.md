# Notices et provenance

Accio PC est le nom du produit et de ses adaptations. Le changement de moteur et de nom ne réattribue pas le code tiers conservé.

- Client iOS : des fichiers hérités de Moonlight iOS et des adaptations restent présents. Les attributions de leurs auteurs et la GPL-3.0 de `LICENSE.txt` sont conservées. Aucune licence propriétaire globale ne leur est substituée. La bibliothèque réseau moonlight-common-c et son sous-module sont retirés de la cible native ; les valeurs d’interface nécessaires aux réglages et aux entrées sont conservées dans `StreamTypes.h`.
- Punktfunk : licence MIT choisie, copyright 2026 unom - Enrico Bühler. Texte complet dans `BuildScripts/Punktfunk/LICENSE-MIT`, source exact et correctifs dans ce même dossier. Les dépendances tierces conservent leurs licences propres.
- X1Kit : licence MIT et attribution dans `X1Kit/LICENSE.md`.
- Les bibliothèques multimédias, cryptographiques et réseau livrées conservent leurs notices respectives. Leur présence doit être contrôlée sur l’artefact final ; cette liste ne remplace pas un inventaire de distribution.

Les noms encore présents dans les identifiants d’installation, le stockage et le trousseau servent à reprendre les données de l’application installée. Les changer exige une migration vérifiée, indépendante de la suppression du protocole réseau.
