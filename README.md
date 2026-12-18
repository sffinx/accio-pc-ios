# Accio PC pour iPhone et iPad

Appli iOS et iPadOS d'Accio PC (iOS 17 minimum) : le bureau du PC sur le téléphone ou la
tablette, en local ou à distance par le réseau privé intégré. Moteur de session : Punktfunk.
Côté PC : le compagnon Windows d'Accio PC.

## Première connexion

Sur l’iPhone ou l’iPad, ajoutez [la source Accio PC](https://github.com/sffinx/accio-pc-ios/releases/download/latest/source.json)
dans SideStore, puis installez l’app. Sur le même réseau, ouvrez le compagnon Windows
et choisissez **Associer un appareil**. Dans l’app, choisissez **Scanner le QR code**
ou **Saisir le code**. Le code à 12 caractères apparaît sur le PC.

Vérifiez le nom du PC et choisissez **Se connecter**. Avec **Plus tard**, il reste
disponible dans **Mes PC**. Pour un autre ordinateur, commencez par **Ajouter un PC**.

## Compilation

- Projet Xcode `AccioPC.xcodeproj`, cible `AccioPC`, produit par `BuildScripts/generer-projet.py`
  (`--verifier` contrôle qu'il est à jour).
- Compilations de référence et tests : GitHub Actions, workflow `ipa.yml`. L'IPA non signée
  (artefact `AccioPC-ipa`) se met à jour par la source SideStore.

## Données

L'identifiant de l'appli, les clés des réglages, le trousseau et la base locale sont gardés d'une
version à l'autre : une mise à jour conserve les PC associés et les réglages.

[Nouveautés](NOUVEAUTES.md) · [Composants tiers](NOTICES.md) · [Licence](LICENSE.txt)
