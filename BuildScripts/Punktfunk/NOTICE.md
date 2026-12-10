# Punktfunk dans Accio PC

Révision amont : `f573047aefe4748545c59f2060e7b8eb202b8b8d`.
Source : https://github.com/punktfunk/punktfunk

Les portions de Punktfunk présentes dans `accio.patch` sont réutilisées sous
la licence MIT jointe dans `LICENSE-MIT`. Les notices des dépendances restent
dans le source amont préparé par `prepare.py`.

Le reste du client iOS est sous l'avis « Tous droits réservés » de
`LICENSE.txt` ; les autres composants tiers et leurs mentions sont listés dans
`NOTICES.md`. Le compagnon Windows, programme distinct, a sa propre licence
dans son dépôt.

Échange de clés : `accio.patch` limite le fournisseur TLS des pairs Punktfunk
(`crates/core/punktfunk-core/src/tls/kx.rs`) aux groupes hybrides de la RFC 10024,
SecP384r1MLKEM1024 d’abord, puis X25519MLKEM768 et SecP256r1MLKEM768. Il sert à la
session QUIC et à l’administration HTTPS. Un pair sans groupe hybride échoue à la
poignée de main, sans repli classique ; les essais du module vérifient les refus
dans les deux sens.
