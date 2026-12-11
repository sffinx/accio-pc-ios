# Enquête : fluidité et qualité de l'image sur iPhone

Dossier pour un agent qui ne voit que GitHub. État du 2026-12-11.

## Le produit

Accio PC sert à utiliser son PC Windows depuis un iPhone, en local ou à distance (Tailscale).

- `sffinx/accio-pc-ios` : l'appli iPhone, en Objective-C. Elle est distribuée par SideStore, et chaque push sur `main` publie une alpha (voir `AGENTS.md` et `NOUVEAUTES.md`).
- `sffinx/accio-pc-compagnon` : le compagnon Windows, en Rust (service, réseau, installation). Il embarque le moteur de diffusion **Punktfunk** (`github.com/punktfunk/punktfunk`, révision amont dans `moteur-natif/source.json`), avec nos modifications dans `moteur-natif/accio.patch`.
- Le client Apple officiel de Punktfunk (`clients/apple/` dans le dépôt Punktfunk) sert de référence : sur le même moteur, il est fluide.

## Symptômes rapportés par l'utilisateur

- L'image saccade et se dégrade par moments, sans raison apparente, même sur un réseau sans perte.
- L'image clignote de temps en temps.
- Avant, c'était stable et fluide. Seule exception : une image dégradée en début de connexion. C'était vrai avec l'ancien moteur, et avant la réécriture du client iPhone (0.15.0-alpha, commit `9eb7f78` et suivants), faite en même temps que le passage à Punktfunk.

## Matériel et réglages de test

- iPhone 15 Pro Max (iPhone16,2), iOS 27.2, écran 120 Hz.
- PC : RTX 3070, Windows 11. Bureau en 2442 × 1230, 120 i/s, HEVC 4:4:4, 30 Mb/s, Wi-Fi, aller-retour 8 à 16 ms.
- Le produit doit marcher sur tout iPhone et iPad (60 et 120 Hz, puces A12 et plus récentes) et toute carte NVIDIA, AMD ou Intel.

## Mesures

Les diagnostics anonymisés sont dans `diagnostics/`. Clés utiles :

- `appli.diag.st` : statistiques [nombre, min, max, moyenne, dernière].
- `appli.diag.an` : anomalies.
- `appli.diag.ev` : événements, avec le temps en ms.
- `appli.live` : état de la session.

| Clé | Sens |
|---|---|
| `rx_fps` | Images reçues par seconde |
| `disp_fps` | Images réellement affichées par seconde : IOSurface affichée relue à chaque vsync |
| `disp_hitch` | Trous de plus de 1,5 période de rafraîchissement, par seconde |
| `disp_gap_ms` | Plus long trou d'affichage sur la seconde |
| `drop_pct` | Pertes réseau |
| `pts_fix_us` | Images dont l'heure de présentation ne croissait pas (0.17.2 et plus) |
| `key_kb` / `key_bpp` | Taille d'une image complète |
| `cur_echo_ms` | Aller-retour du pointeur |
| `picture_stuck` | Image inchangée 2 s alors que le flux continue |

Résultat typique en 0.17.3 : `rx_fps` 123, `disp_fps` 77 (jusqu'à 15), `disp_hitch` 13 /s, `disp_gap_ms` jusqu'à 173, `drop_pct` 0, et 3 `picture_stuck` en 5 s. **Le réseau et le PC livrent tout ; les images se perdent entre le décodage et l'écran de l'iPhone.** Il faut aussi vérifier que la mesure `disp_fps` est juste.

Le journal du moteur côté PC n'est pas joint. Il faut le demander à l'utilisateur si nécessaire.

## Déjà essayé dans `AccioPC/Stream/AccioRenduVideo.m`, sans régler le problème

- 0.16.2 : chien de garde `surveillerAffichage`. Il recrée la couche (`nouvelleCouche`) et demande une image complète. Chaque réparation se voit comme un clignotement.
- 0.17.2 : heure de présentation strictement croissante. Le chien de garde exige au moins 20 i/s envoyées au décodeur.
- 0.17.3 : `kCMSampleAttachmentKey_DisplayImmediately`, comme le client Punktfunk. L'alerte « image complète très compressée » a été retirée.
- Côté moteur, dans `accio.patch` : affinage d'une image immobile (`PUNKTFUNK_TOPOFF_MS`), préréglage NVENC P4 avec repli plus rapide, références acquittées coupées par défaut, 4:4:4 refusé sous 0,05 bit/pixel, `PUNKTFUNK_VBV_FRAMES=4`. Le pointeur est envoyé à part et dessiné par l'iPhone.

## Pistes non vérifiées

1. La boucle `afficher:` : CADisplayLink, réserve d'une image, envoi de toutes les images en attente à chaque vsync.
2. L'utilisation d'`AVSampleBufferDisplayLayer` par rapport au client Punktfunk (`clients/apple/Sources/PunktfunkKit/Video/` : `Stage2Pipeline.swift`, `StreamPump.swift`, `SamplePack.swift`).
3. L'ancien affichage stable : `git show 4d872d9:Limelight/Stream/VideoDecoderRenderer.m` dans `accio-pc-ios`, avec ses appelants dans le même commit.
4. Les rafales d'images du moteur : `Restamp` dans `crates/host/pf-frame/src/pace.rs`, `crates/host/pf-encode-session/src/drive.rs`.
5. Le débit automatique et la qualité qui varie : `AccioConnexion.m` (`bitrate_kbps = 0`, plafond) et le régulateur du moteur.

## Règles du projet

- Textes d'interface et commits en français, avec des accents corrects. Les textes d'interface sont minimaux : voir `AGENTS.md`.
- Aucun nom « Sunshine » ni « Moonlight » dans l'appli ou les textes visibles.
- Les commits ne portent ni ligne `Co-Authored-By` ni signature d'agent.
- Chaque version publiée porte un nouveau numéro `0.x.y-alpha`, avec sa section dans `NOUVEAUTES.md`.
- Toute modification du moteur passe par `moteur-natif/accio.patch` et `source.json` du compagnon. Il faut alors régénérer l'arbre et le SHA-256 : voir `moteur-natif/` et `outils/`.
