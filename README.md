# Accio PC pour iPhone et iPad

Client de bureau à distance Accio PC, iOS et iPadOS 17 minimum. Le moteur de session est Punktfunk. Le compagnon Windows, AccioVDD et le réseau privé intégré fournissent le bureau local ou distant.

Le projet Xcode est `AccioPC.xcodeproj`, cible `AccioPC`. Les compilations de référence et les tests passent par GitHub Actions, workflow `ipa.yml`. L’artefact est `AccioPC-ipa` ; l’IPA non signée se met à jour par la source SideStore existante.

Les gestes, le zoom, le clavier, les réglages et la direction artistique sont propres à la version personnalisée d’Accio PC. Les identifiants persistants de l’installation sont conservés pour garder les données et les mises à jour.

Le retrait des transports historiques est en cours sur `codex/accio-native-only`. Les canaux avancés de manette et de stylet ne sont pas déclarés validés. Voir [les notices et la provenance](NOTICES.md), [la licence applicable au client](LICENSE.txt) et [les nouveautés](NOUVEAUTES.md).
