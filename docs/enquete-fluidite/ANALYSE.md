# Fluidité et qualité vidéo — analyse, corrections et validation

11 décembre 2026 — version préparée **0.17.4-alpha**.

## 1. Résultat de l'enquête

Plusieurs défauts de code sont établis. Le détecteur iOS confondait une allocation IOSurface
avec une image présentée, puis recréait la couche et demandait une image clé sur cette
observation incertaine. Le moteur PC pouvait dépenser incorrectement son crédit de cadence,
dater un affinage à sa lecture plutôt qu'à sa soumission, dégrader P4 sur quelques retards
isolés et bloquer la remontée du débit à cause du retard du fil d'envoi. Le client ne donnait
pas au contrôleur natif les résultats de décodage nécessaires pour distinguer cette charge.

Les corrections séparent réception, décodage matériel, récupération et présentation. Elles
suppriment les réinitialisations fondées sur l'ancien compteur, corrigent les défauts PC
reproductibles et rendent les décisions de débit observables dans le même export.

**Les anciens nombres 123 images reçues/s et 77 images affichées/s ne prouvent pas que
46 images/s se perdaient dans l'iPhone.** Le compteur d'affichage était indirect et les
fenêtres n'étaient pas appariées. Les journaux PC démontrent une chute de la cible d'encodage
jusqu'à 2 Mb/s, mais ne permettent pas d'attribuer toutes les baisses à une seule cause.
Le débit sortant d'environ 5 Mb/s ne démontre notamment pas un plancher NVENC à 5 Mb/s.

Les tests automatisés décrits plus bas valident des propriétés et reproduisent plusieurs
anciens défauts. La fluidité perçue, la qualité des couleurs, le HDR et l'énergie doivent
encore être mesurés sur appareils. Le protocole de cinq minutes est conçu pour récupérer
les informations nécessaires en une seule session coordonnée.

## 2. Corpus, révisions et horloges

| Source | Révision ou provenance | Utilisation |
| --- | --- | --- |
| Client iOS étudié | `enquete-fluidite`, `a1676cb88c21d9564212c7f01d61eb4fb3dd0bdf` | Code et dossier de départ |
| iOS publié au début de l'enquête | `367acc69aa90ba67c2b695c9c47dff7ba38a7c1e` | 0.17.3-alpha |
| Ancien affichage rapporté stable | `4d872d9:Limelight/Stream/VideoDecoderRenderer.m` | Comparaison historique, sans reprise de code GPL |
| Compagnon de départ | `4ca12eb9996eacaa0463f24d1413212f967c760d` | Configuration, patch moteur et export |
| Moteur amont épinglé par les deux recettes | `f573047aefe4748545c59f2060e7b8eb202b8b8d` | Contrats transport, récupération et client Apple |
| Diagnostics iOS | Cinq JSON conservés dans [diagnostics](diagnostics/) | Données existantes, laissées intactes |
| Journal PC supplémentaire | Extrait fourni dans la conversation, sessions 6 à 10 | Observations chiffrées ci-dessous ; une partie de l'extrait est tronquée |

Les journaux moteur utilisent UTC, suffixe `Z`. Le 11 décembre 2026, l'heure de Paris vaut
UTC+1 : `12:53:06Z` correspond à `13:53:06` à Paris. Les événements iOS sont relatifs au
lancement de l'application ; leur origine se trouve dans le diagnostic. Il faut relier les
origines avant d'aligner des événements, et garder l'incertitude d'horloge entre machines.

Le script [analyser-diagnostics.py](analyser-diagnostics.py) lit les cinq rapports et signale
les historiques qui se recouvrent. Les deux exports 0.17.2 sont des extraits cumulatifs d'un
même historique ; ceux de 0.17.3 se recouvrent également. **Leurs compteurs ne s'additionnent
pas.** Le script n'invente ni taux de perte d'affichage ni correspondance image par image.

L'extrait PC personnel n'est pas ajouté au dépôt. Les valeurs utiles sont retranscrites
sans noms, adresses, identifiants de profil ou chemins personnels. Ce tableau n'est pas
une archive exhaustive ni un journal dont l'intégrité pourrait être attestée par un hash.

## 3. Ce que les diagnostics historiques démontrent

### 3.1 Le compteur `disp_fps` mesurait des changements de surface

Dans la version de départ,
[`AccioRenduVideo.m:339–380`](https://github.com/sffinx/accio-pc-ios/blob/a1676cb88c21d9564212c7f01d61eb4fb3dd0bdf/AccioPC/Stream/AccioRenduVideo.m#L339-L380)
relit `copyDisplayedPixelBuffer`, extrait `IOSurfaceGetID` et compte un changement
d'identifiant. Un identifiant de stockage ne constitue pas un numéro d'image ; les surfaces
d'un pool peuvent être réutilisées. Un sondage périodique peut donc revoir la même allocation
après plusieurs images. Les contrats Apple et les sources sont détaillés dans
[COMPARAISON.md](COMPARAISON.md).

Contre-exemple logique : avec trois surfaces recyclées à 120 images/s, un sondage toutes les
0,5 seconde arrive après 60 images, soit un nombre entier de tours du pool. Il peut retrouver
le même identifiant malgré un flux continu. Ce contre-exemple invalide la méthode de preuve ;
**il ne prétend pas mesurer un pool de trois surfaces sur le téléphone testé**.

Le compteur ajoutait d'autres biais : il ne publiait une fenêtre que si elle contenait au
moins dix changements ; les écarts d'au moins une seconde étaient exclus des accrocs ; un
changement n'était retenu que si des images avaient aussi été enfilées. Les arrêts et les
faibles cadences pouvaient donc disparaître des agrégats. Une moyenne de ces fenêtres ne
représente pas toute la session.

### 3.2 Les fenêtres de réception et de présentation étaient incompatibles

La réception mettait à jour une fenêtre au passage d'une image dans
[`AccioConnexion.m`](https://github.com/sffinx/accio-pc-ios/blob/a1676cb88c21d9564212c7f01d61eb4fb3dd0bdf/AccioPC/Stream/AccioConnexion.m#L165-L212).
En l'absence de nouvelles images, la dernière fenêtre pouvait rester affichée. La boucle
d'interface lisait ce résultat toutes les cinq secondes, tandis que le compteur de surfaces
publiait environ une fois par seconde. Dans `diag-2026-12-11-131759.json`, `rx_fps` contient
trois observations, contre onze pour `disp_fps`.

| Agrégat du rapport 13:17:59 | Nombre | Minimum | Maximum | Moyenne | Dernier |
| --- | ---: | ---: | ---: | ---: | ---: |
| `rx_fps` | 3 | 118,1 | 125,8 | 123 | 125,8 |
| `disp_fps` historique | 11 | 15 | 95 | 76,8 | 77 |
| `disp_hitch` historique | 11 | 6 | 21 | 13,1 | 13 |
| `disp_gap_ms` historique | 11 | 66,7 | 173,1 | 94,6 | 173,1 |

Source : [rapport JSON](diagnostics/diag-2026-12-11-131759.json), clés `appli.diag.st`.
La division des moyennes `77/123` n'a donc pas de sens comme taux de conservation des images.
Les valeurs `drop_pct=0` décrivent le compteur de pertes réseau disponible ; elles ne
mesurent ni chaque file du décodeur ni le retard de présentation.

### 3.3 Le chien de garde déclenchait une action destructrice sur cette mesure

[`surveillerAffichage`, lignes 390–421](https://github.com/sffinx/accio-pc-ios/blob/a1676cb88c21d9564212c7f01d61eb4fb3dd0bdf/AccioPC/Stream/AccioRenduVideo.m#L390-L421)
sondait cette même identité toutes les 0,5 seconde. Après environ deux secondes sans
changement observé et avec suffisamment d'images enfilées, il recréait la couche puis
demandait une image clé. Cette opération détruisait l'état de présentation et de décodage
porté par l'ancienne couche. Un tel reset peut produire le clignotement et une attente de
nouvelle référence, même si sa condition de déclenchement ne prouve pas un gel réel.

Dans le rapport 13:17:59, les trois alertes apparaissent à 12 049, 14 574 et 17 100 ms ; les
demandes de clé suivent à 12 053, 14 577 et 17 105 ms. Les intervalles entre demandes sont
2 524 et 2 528 ms. L'état de couche déclaré est prêt, sans demande de flush. Cela établit
le fonctionnement de cette boucle de réparation, pas la cause optique du supposé gel.
L'avertissement PC qui reconnaît une périodicité proche de deux secondes reste une
heuristique : la périodicité seule ne distingue pas backlog, décodage lent et watchdog.

### 3.4 Les PTS et la taille d'une image clé étaient surinterprétés

Le code convertissait les nanosecondes source en microsecondes, puis journalisait
`dernier - courant` **avant** d'ajouter une microseconde. Le rapport 13:53:15 compte 2 547
corrections, toutes avec un écart agrégé nul. Cela prouve des égalités après conversion ;
cela ne prouve ni un recul de plusieurs millisecondes ni la cause PC corrigée plus bas.
Voir [`AccioRenduVideo.m:284–298`](https://github.com/sffinx/accio-pc-ios/blob/a1676cb88c21d9564212c7f01d61eb4fb3dd0bdf/AccioPC/Stream/AccioRenduVideo.m#L284-L298).

Un IDR petit sur un bureau simple n'est pas nécessairement flou. `key_kb` et `key_bpp`
restent des mesures de taille ; aucune alerte de mauvaise qualité n'est déduite du seul
nombre d'octets. Il faut une scène comparable et une capture visuelle.

Enfin, la boucle réseau au display link et la réserve d'une image existaient également
dans l'ancien renderer rapporté stable. Leur présence seule ne constitue donc pas une
preuve de régression. L'architecture est changée parce qu'elle permet une séparation des
étapes et un contrôle des files, avec des compromis explicites.

## 4. Ce que les journaux PC ajoutent

Les sessions décrites négocient HEVC, 8 bits, 4:4:4, 2442 × 1230 à 120 images/s. Le moniteur
capturé est annoncé à 240 Hz. La consigne utilisateur, la fréquence de l'écran source, le
débit accepté par l'encodeur et le débit réseau sont quatre grandeurs différentes.

| Session et heure UTC | Observation | Conclusion permise |
| --- | --- | --- |
| 6, 11:19:55–11:19:57 | P4 ouvert puis P1 environ deux secondes après ; débit ensuite 30→21 Mb/s | Le passage rapide de preset et les changements de consigne sont réels |
| 7, 12:17:42–12:19:47 | Débit initial adapté à 12,675, puis 17,745 ; baisses successives jusqu'à 3,603 Mb/s | La qualité n'est pas maintenue au plafond utilisateur de 30 Mb/s |
| 7, 12:19:47–12:38:36 | Long plateau autour de 3,6–3,8 Mb/s ; trafic sortant autour de 4,1 Mb/s ; nombreuses fenêtres sans perte signalée | Une faible cible persiste longtemps ; l'ancien export ne donne pas sa raison complète |
| 7, 12:39:24–12:39:26 | Cible 2 Mb/s ; `behind_score=10`, `chain_us=0`, `encode_pressure=false`, chemin distant | Le refus de remontée se déclenche sans mesure positive de pression d'encodage |
| 7, 12:40–12:46 | Cible 2 Mb/s, trafic sortant environ 5 Mb/s, temps moyen publié autour de 3,1 ms | L'écart entre cible et trafic mérite des mesures de charge utile distinctes |
| 8, 12:53:08.964–12:53:09.766 | Sonde demandée à 810 988 kbit/s pendant 800 ms ; 81 100 800 octets et 69 300 paquets envoyés | Une sonde volumineuse a coexisté avec le démarrage vidéo ; le trafic de la fenêtre inclut cette sonde |
| 8, fenêtre de 39 s | 185 demandes de clé, 12 IDR, huit baisses, cible finale 2 Mb/s | Les demandes et les IDR réellement émis sont deux compteurs différents |
| 9, 12:53:48–12:54:01 | 30→21→14,7→10,29→7,203→5,042 Mb/s ; avertissement périodique à 2,5 s | Les coupes successives à environ 70 % sont visibles ; leur attribution exige le contexte du client |
| 10, 12:54:09–12:54:21 | 30→21→14,7 Mb/s ; 11 demandes de clé et deux IDR | Le phénomène se reproduit sur une autre connexion courte |

Une estimation de lien à 269, 108 ou 25 Mb/s est une valeur transmise par le contrôleur,
pas une mesure garantie de capacité soutenue. Inversement, des compteurs d'envoi locaux à
zéro perte ne prouvent pas l'absence de délai ou de congestion plus loin dans le trajet.

### 4.1 Défauts moteur corrigés et preuves dans le code

Les chemins de cette table sont relatifs au moteur préparé par la recette compagnon.
L'arbre **avant** est `0c8a92d6347d995b9242e6ed1f078d73c303acf2`, l'arbre **après**
`4525475504f2530311196a8351cf241c29727eb1`. Les objets préparés sont reconstruits avec
`moteur-natif/prepare.py` ; les changements se consultent également dans la
[PR compagnon nº 7](https://github.com/sffinx/accio-pc-compagnon/pull/7).

| Défaut établi | Preuve avant | Correction après |
| --- | --- | --- |
| P4 dégradé sur quelques retards isolés | `crates/host/pf-encode-session/src/drive.rs:948`, `persistently_late` : fenêtre de 2 s, trois retards et 1 % suffisent ; commentaire calibré sur une RTX 3070 | `drive.rs:965–972` : retirer ce critère et conserver la garde existante sur les retards consécutifs pendant environ 250 ms, minimum huit images |
| Affinages et récupérations ne dépensant pas leur crédit | `drive.rs:452`, `take_next` : `credit.spend()` seulement sur une composition | `drive.rs:461` : même budget pour chaque image sélectionnée ; priorité de récupération conservée |
| Minuterie échue sans travail admissible | `drive.rs:624`, `timer_due` ignore une composition déjà en attente de crédit | `drive.rs:637` : minuterie d'affinage soumise à la même condition d'éligibilité que l'affinage |
| Affinage daté à la lecture par l'hôte | `crates/host/punktfunk-capture-worker/src/pool.rs:176` met la capture à zéro ; `pf-capture/src/windows/remote/au_assembly.rs:35,149` remplace alors par l'heure de lecture, pour chaque fragment | `au_assembly.rs:151` : premier PTS de l'AU conservé, capture si disponible, sinon heure réelle de soumission de l'affinage |
| Retard d'envoi transformé en plafond encodeur | `punktfunk-host/src/native/stream/encode.rs:545,792` : durée encode distante exclue, mais retard du fil hôte retenu | `encode.rs:118,550,803` : aucun verdict de pression encodeur distant à partir de ces durées non isolées ; contrôle local conservé |
| Worker du produit pris pour une application concurrente | `punktfunk-host/src/telemetry/encoder_sessions.rs:189`, `is_ours` omet le capture-worker | Ajout du nom réel du worker, sans distinction de casse |

La garde de 250 ms était déjà une adaptation Accio : elle n'est pas présentée comme une
règle amont universelle. Le mécanisme reste fonction du budget de la cadence demandée,
sans réglage par modèle de GPU. Les tests couvrent notamment 30, 60 et 120 images/s.

Contre-épreuve d'horodatage : une capture à maintenant−6 ms est suivie d'un affinage soumis
à maintenant−3 ms puis d'une nouvelle capture à maintenant−2 ms. Tous sont lus maintenant.
L'ancienne logique place l'affinage après la capture suivante ; la correction conserve
l'ordre temporel de soumission. Deux fragments du même AU lus à 17 ms d'écart gardent
désormais le même PTS. Ce test n'est pas une mesure de l'ampleur du problème dans les JSON.

### 4.2 Ne pas déplacer la confusion de mesure

La durée distante `driver_split.encode` est soumission→publication. Dans `Drive::publish`,
le worker peut attendre un emplacement partagé jusqu'à 250 ms, puis écrit les octets et
prend seulement ensuite `qpc_published`. Ce span et `Report::note_encoded` peuvent donc
inclure de la contre-pression. Les utiliser comme une mesure GPU isolée aurait maintenu
une boucle où un retard réseau empêche ensuite la remontée du débit.

La correction conserve ces durées pour le diagnostic mais les exclut du veto « encodeur
distant en retard ». Les autres contrôles réseau/décodage et la garde du worker restent
présents. Cela corrige une attribution fausse ; cela ne prétend pas mesurer directement
l'occupation matérielle de toutes les cartes.

Autre correction nécessaire : l'ancien `drive.published` comptait les **fragments**. La
ligne `published=1330 win_ms=10005` ne prouve pas, seule, 133 images/s. Le nouveau journal
sépare `published` (AU complets), `chunks` et `encoded` (encodages terminés, y compris si
la publication échoue). Le résumé compagnon préfère `encoded`, ou `submits` pour les
anciens journaux. Les compteurs de composition, affinage, pointeur et récupération
décrivent les sélections ; une image encore en vol peut traverser une frontière de fenêtre.

### 4.3 Pas de modification spéculative d'un plancher à 5 Mb/s

La commande de débit traverse `remote/encoder.rs`, le contrôle du worker et la
reconfiguration du backend. Le chemin NVENC réécrit CBR, `averageBitRate`, `maxBitRate` et
le VBV applicable, puis ne confirme sa cible qu'après réussite. Le plancher générique
trouvé vaut **500 kbit/s**, pas 5 Mbit/s. Une preuve de commande perdue ou de plancher à
5 Mbit/s n'a pas été obtenue.

Le nouveau diagnostic permet de confronter la demande, sa résolution, l'acquittement du
backend, les octets encodés, les octets publiés et les octets envoyés. Les sondes, FEC,
en-têtes et audio expliquent une partie possible de l'écart, mais ne sont pas déclarés
responsables de tout le plateau sans ces mesures.

## 5. Nouvelle chaîne iOS et compromis retenus

```mermaid
flowchart TD
  A["AU reçues et admission native"] --> B["File vidéo indépendante"]
  B --> C["VideoToolbox matériel"]
  C --> D{"Référence saine ?"}
  D -->|Oui| E["Une image décodée en attente"]
  D -->|Non| F["Conserver la dernière image saine"]
  E --> G["Échéance Metal et présentation"]
  C --> H["Temps de décodage et récupération"]
  H --> A
  G --> I["Horodatage présenté et diagnostic"]
```

### Réception et décodage

`AccioRenduVideo.m::pomperVideo` retire les AU sur une file série dédiée. Une attente réseau
de 50 ms au maximum n'occupe plus le fil principal. Les octets de chaque AU sont copiés
avant que le prochain retrait n'invalide la vue empruntée du cœur. Le bloc CoreMedia en
devient propriétaire. Les unités Annex B invalides font refuser l'image entière ; une
référence comprimée partiellement copiée n'est pas envoyée au décodeur.

VideoToolbox est ouvert avec exigence de décodage matériel. Codec, profondeur, chroma et
plage complète/vidéo proviennent du format négocié et des paramètres du flux. Une création
impossible remonte une erreur explicite ; elle ne remplace pas silencieusement le format
par du logiciel ou du 4:2:0. Les sondes de capacités existantes restent la base de l'offre,
sans déduire une capacité 4:4:4 du seul nom d'une puce.

Au plus deux soumissions VT sont en vol. L'attente de leurs callbacks se fait sur la file
vidéo, jamais sur main. Les résultats alimentent le contrôleur natif avec un temps
retrait→sortie VT, séparé du temps de présentation. Ce temps inclut la préparation et
l'attente d'une place de décodage ; ce n'est pas une durée pure du circuit matériel.

Deux horloges restent distinctes. Le PTS source brut est conservé pour la corrélation PC,
les égalités/reculs et les traces. CoreMedia reçoit une horloge locale de soumission,
ordre/cadence nominale, garantissant des PTS uniques. Ce choix respecte le
[contrat `CMSampleBufferCreateReady`](https://developer.apple.com/documentation/coremedia/cmsamplebuffercreateready(allocator:databuffer:formatdescription:samplecount:sampletimingentrycount:sampletimingarray:samplesizeentrycount:samplesizearray:samplebufferout:))
sans masquer une anomalie source. Cette horloge locale ne pilote pas Metal et n'est pas
utilisée comme mesure de latence réseau.

Le client ne propose pas la renégociation dynamique `reformat`. Un changement non demandé
de codec/profondeur/chroma est donc refusé explicitement, plutôt que décodé avec l'ancien
format ou transformé en boucle de demandes de clé. Une nouvelle description compatible,
notamment de dimensions, renouvelle le décodeur et la géométrie.

### Récupération et références

L'admission native, `recovery_reset`, `recovery_on_frame`, `recovery_on_decoded` et la
notification d'absence de sortie sont reliées au cycle VT. Une image comprimée de référence
n'est pas supprimée arbitrairement pour raccourcir la file. Le remplacement pour fraîcheur
se fait **après décodage**, parmi les pixels qui ont franchi le contrôle de récupération.
FEC, réassemblage, retransmissions et récupération existaient déjà dans le cœur ; la PR
ne les présente pas comme des fonctions inventées à cette occasion.

La revue asynchrone a aussi révélé un défaut dans le cœur : un ancien callback portant
`FLAG_SOF` pouvait lever une attente armée par une perte plus récente. Le watermark d'ordre
ne filtrait auparavant qu'une preuve locale. La correction filtre toutes les preuves
d'images antérieures ; lorsque `Lost` ou `NoOutput` arme une attente entre deux admissions,
aucune ancienne preuve numérotée n'est acceptée avant l'établissement du nouveau watermark.
Deux tests reproduisent l'échec précédent, puis passent avec le correctif. Un vrai IDR ou
une preuve d'ancrage postérieure peut toujours lever l'attente.

### Présentation, géométrie et couleurs

`AccioPresentationVideo` conserve au maximum une image décodée en attente et deux drawables.
Il sélectionne les pixels récents avant l'échéance donnée par `CAMetalDisplayLink`, avec
une marge issue du coût CPU/GPU observé. Il conserve les pixels jusqu'à la fin des commandes
GPU et de leur callback de présentation. Il ne soumet pas de nouveau rendu quand aucune
image n'arrive. Le display link reste actif en premier plan ; aucune réduction de batterie
globale n'est annoncée sans mesure.

Core Image utilise un contexte réutilisé et la même file Metal que le rendu. Le chemin
courant ne crée pas de `CGImage` et ne lit pas les pixels sur CPU. La capture diagnostique,
faite à la demande, constitue une exception explicite. La présentation respecte les
dimensions de présentation CoreMedia, l'aperture utile et le ratio des pixels, tout en
conservant les transformations de zoom et les coordonnées de la souris.

Le chemin SDR produit sRGB/BGRA8 ; le chemin HDR utilise RGBA16Float, une couleur linéaire
étendue BT.2020 et les métadonnées EDR. Dix bits SDR ne sont pas assimilés au HDR. Les
metadata sont appliquées avant l'acquisition du drawable suivant. L'échelle optique 100
suit l'exemple Apple ; la correspondance de luminance de toute la conversion n'est pas
considérée comme calibrée avant l'essai sur mire. Le transfert HLG AV1 utilise le code 18.
Voir [les sources Apple et les limites](COMPARAISON.md).

### Cycle de vie et interface

La première image est annoncée à l'application après un `presentedTime` positif, puis
validation de la génération et de l'état sur main. Un callback ancien ne peut pas retirer
prématurément l'indication de connexion. À l'arrêt, le transport reste vivant jusqu'à la
fin de la file vidéo et des callbacks VT. À la suspension, les résultats anciens sont
écartés ; au retour, le premier plan est publié avant la demande de reprise. Le démarrage
lit aussi l'état réel de l'application si le handshake se termine en arrière-plan.

Le réglage « Image régulière » n'est plus proposé : la synchronisation est automatique.
Sa donnée historique reste lisible pour la compatibilité des préférences et apparaît comme
`legacy_pacing` dans le diagnostic. Ce n'est pas un interrupteur affiché puis ignoré.
Le signal `picture_stuck` reste diagnostique ; il ne recrée plus de couche et ne déclenche
plus de demande de clé.

## 6. Débit adaptatif et sondes

Le mode automatique est conservé. Le plafond configuré borne la qualité recherchée ; il
n'est pas remplacé par un débit fixe qui supposerait tous les réseaux fiables. Le choix
de chroma et la disponibilité matérielle restent négociés et visibles.

La sonde native utilise maintenant la plus petite limite entre le plafond du flux et la
limite opérateur. La marge de sonde de deux fois la limite et la rampe 10/7 restent
explicites : **le plafond vidéo n'est pas présenté comme un plafond absolu de trafic de
sonde**. Pour un plafond vidéo de 30 Mb/s, le test vérifie une sonde bornée à 60 Mb/s dans
le chemin automatique concerné, au lieu de sonder à deux fois le plafond géométrique du
flux, soit plus de 800 Mb/s dans les journaux fournis. Les modes de sonde seuls, les valeurs explicitement fixées et leurs priorités
conservent leurs contrats testés.

Les coupes du contrôleur ne sont pas supprimées globalement. Une vraie perte, une file
cliente qui s'accumule ou un décodage trop lent peuvent justifier une baisse. Le diagnostic
expose maintenant le motif évalué, la dernière famille de baisse et le débit acquitté.
Le diagnostic ne transforme pas un motif algorithmique en preuve physique indépendante.

## 7. Diagnostic 0.17.4 : lecture sans ambiguïté

### Stockage et repères

Le diagnostic ajoute 360 fenêtres vidéo et 64 traces d'images atypiques dans des anneaux
bornés. Chaque enregistrement a un numéro de séquence et un `t_ms` relatif au lancement.
`session_start_ms` distingue plusieurs sessions dans un même historique. La durée `dt`
est celle effectivement écoulée : une fenêtre retardée ne prétend pas durer une seconde.
Les valeurs inconnues sont `null`, les nombres non finis sont rejetés. Les statistiques
ne réarrondissent plus la moyenne à chaque échantillon.

Les traces détaillées portent sur les images atypiques ; elles ne sont pas un enregistrement
de toutes les images. Les limites des anneaux et le vieillissement doivent être consultés
avant de conclure à l'absence d'un événement. L'export PC conserve au plus six minutes et
720 lignes pertinentes, en appliquant son nettoyage habituel des données personnelles.

### Réception, décodage et présentation sur la même fenêtre

| Champs | Signification et limite |
| --- | --- |
| `rx`, `dec`, `pres_in`, `disp`, `dt` | AU retirées, sorties VT valides, images proposées au présentateur, présentations positives ; une image en vol peut traverser la frontière de fenêtre |
| `rx_fps`, `dec_fps`, `disp_fps` | Compteurs divisés par le même `dt`, zéros inclus en session active |
| `au_pending_max`, `pending` | Pic de la file d'AU observé au retrait et présence d'une image décodée en attente |
| `queue_drop` | Pixels remplacés après décodage ou callbacks trop anciens ; ce n'est pas une perte réseau |
| `vt_drop`, `disp_drop`, `recovery_hold` | Sortie abandonnée par VT, drawable non présenté, image retenue pendant récupération |
| `pts_equal`, `pts_back` | Égalités et reculs du PTS source brut, avant toute horloge locale VT |
| `screen_max_hz`, `target_hz`, `display_hz`, `tick_hz` | Maximum déclaré de l'écran, cadence négociée, cadence observée des cibles Metal et fréquence des callbacks ; `display_hz` n'est pas une mesure optique de dalle |
| `decode_ms_*` | Retrait AU→callback VT |
| `dec_to_disp_ms_*` | Callback VT→horodatage présenté |
| `pull_to_disp_ms_*` | Retrait AU→horodatage présenté, **pas** latence complète geste→écran |
| `gpu_ms_*` | Durée GPU exposée par le command buffer si disponible |
| `au_age_ms_*` | Âge entre disponibilité et retrait, dans l'horloge civile du client ; inconnu si l'horloge recule |

Les distributions donnent nombre, p50, p95, p99 et maximum. Les quantiles sont des bornes
supérieures de classes d'histogramme, plafonnées au maximum réellement observé ; ils ne
sont pas des percentiles exacts calculés sur tous les échantillons conservés. Une
distribution vide conserve `null`, et son nombre vaut zéro.

`disp_fps` utilise le [contrat Metal `presentedTime`](https://developer.apple.com/documentation/metal/mtldrawable/presentedtime) :
un timestamp fini et positif confirme la présentation rapportée par le système. Zéro
n'est pas compté comme une image affichée. Cela fournit une mesure beaucoup plus directe
que l'identifiant de surface ; cela ne remplace pas une caméra pour mesurer les photons,
la netteté du mouvement ou le comportement complet du balayage.

`disp_hitch` déduplique les cibles présentées trop tard (`target_miss`) et les grands écarts
avec des pixels admissibles disponibles à temps (`eligible_gap`). `ready_stall` indique
une attente de pixels admissibles sans nouvelle présentation. Le gap brut est conservé,
mais un bureau immobile ou une source à 100 images/s sur un écran à 120 Hz ne doit pas
devenir automatiquement une série de défauts. Si le système fournit des cibles plus
espacées, cette API seule ne distingue pas toujours une décision de cadence du système
d'un callback main retardé. **Un `disp_hitch=0` isolé ne certifie pas toute la fluidité.**

### État du contrôleur natif

La nouvelle API `PunktfunkVideoDiagnosticV1`, ABI 87, lit des snapshots sans vider les files.
Le wrapper interroge au plus quatre fois par seconde ; la fenêtre locale publie le dernier
état disponible. Les fenêtres ABR internes durent environ 750 ms et possèdent leur propre
origine : elles ne sont pas artificiellement alignées sur la seconde de présentation.

| Champs `native_*` | Lecture |
| --- | --- |
| `version`, `valid`, `status`, `sample_ms`, `age_ms` | Version du contrat, champs connus, résultat et fraîcheur du snapshot |
| `start_kbps`, `ack_kbps` | Valeur initiale et dernière cible acquittée ; aucune n'est un débit réseau mesuré |
| `window_ms`, `window_age_ms`, `window_dt_ms`, `discarded` | Identité, âge, durée réelle et exclusion éventuelle de la fenêtre ABR |
| `ceiling_kbps`, `operator_kbps`, `window_kbps`, `request_kbps` | Bornes applicables, cible de fenêtre et demande émise si présente |
| `actual_kbps` | Débit reçu utilisé par le régulateur, hors sondes et avec sa réservation audio ; ce n'est pas la charge utile produite par NVENC |
| `reason`, `last_cut` | Motif de la fenêtre courante et dernière famille de baisse, qui peut persister tant qu'aucune remontée n'a eu lieu |
| `loss_ppm`, `dropped`, `socket_drops`, `flushed`, `backlog` | Indices utilisés par le contrôleur, à interpréter sur sa fenêtre et avec ses marqueurs de validité |
| `recovery_kf`, `starved_kf` | Demandes classées par le contrôleur ; certaines demandes après sonde sont neutralisées dans son jugement, ce ne sont donc pas tous les IDR bruts |
| `decode_us`, `encode_us`, `owd_us` | Échantillons connus du contrôleur ; leur validité et leur provenance doivent être conservées |
| `link_kbps`, `link_source` | Estimation du lien et origine ; un plancher de secours n'est pas une capacité mesurée |
| `probe_active`, `probe_done`, `probe_ramp`, `probe_kbps`, `probe_ms` | Activité et dernière consigne de sonde, pas un débit vidéo |
| `recovery_hold`, `decode_reporting`, `pending` | État de récupération, feedback décodage et file native |

Codes `reason` : 1 propre, 2 calme, 3 incident isolé, 4 image perdue, 5 purge, 6 perte de
fragments, 7 délai, 8 décodage, 9 encodage, 10 demandes de clé. Zéro signifie indisponible
ou fenêtre écartée. `last_cut` : 0 aucune, 1 pertes, 2 réparations, 3 décodeur, 4 encodeur,
5 délai. `link_source` distingue ports Ethernet (1), mesure (2) et plancher de secours (3).

Il ne faut pas additionner des snapshots portant le même `window_ms`. Une lecture retardée
peut manquer une fenêtre ; l'API est un état récent, pas un historique exhaustif des
décisions. Les événements `video_rate` complètent la lecture quand une demande ou un
acquittement change. Cette limite reste visible plutôt que masquée par un compteur inventé.

### Chaîne PC

`encoder_kbps` décrit la cible acceptée par le backend. `encoded_kbps` mesure les octets
produits par l'encodeur ; `published_kbps`, ceux passés dans la mémoire partagée. Ces deux
derniers excluent en-têtes réseau, FEC, retransmissions, sondes et audio. `wire egress` et
`link health` gardent leur portée réseau. Les nouvelles lignes de demande/résolution et de
confirmation backend permettent de vérifier chaque changement au lieu de supposer qu'une
consigne affichée est appliquée.

Les événements de négociation, ouverture VT et première sortie de pixels détaillent le
codec, la profondeur, la chroma, le format demandé, le format réellement obtenu et les
metadata couleur disponibles. Le diagnostic associe ainsi la qualité observée au chemin
effectivement utilisé.

## 8. Enseignements des autres implémentations

La [comparaison sourcée](COMPARAISON.md) sépare code public et déclarations d'éditeurs.
Au SHA Punktfunk épinglé, le chemin iOS par défaut est VT explicite puis Metal avec
CAMetalDisplayLink. Son ancien chemin AVSampleBufferDisplayLayer ne représente pas ce
défaut iOS ; copier seulement `DisplayImmediately` ne reproduisait pas l'architecture.

Moonlight illustre une réserve explicite d'une image, conditionnée par le rafraîchissement
réel. Chromium fournit un exemple de capture bornée, de remplacement d'une image brute
avant encodage, de contrôle de débit et de raffinement fini. Ces emplacements d'abandon
ne sont pas interchangeables avec la suppression d'une référence comprimée reçue.
Parsec documente le couplage réseau/encodage et le décodage matériel ; ses files internes
fermées ne sont pas reconstituées par supposition. Les informations publiques de Steam
servent à définir les observations utiles, sans lui attribuer un algorithme non publié.

La solution retenue privilégie la fraîcheur avec une file de pixels bornée, conserve les
références nécessaires au décodage et mesure les étapes. Elle ne reprend pas une constante
spécifique à un appareil comme réglage universel. Aucun code GPL n'est copié dans le produit.

## 9. Changements et reproductibilité

| Ensemble | Fichiers principaux |
| --- | --- |
| Décodage, admission, cycle de vie | `AccioPC/Stream/AccioRenduVideo.m`, `AccioConnexion.m/.h`, `AccioSession.m` |
| Présentation et mesures | `AccioPresentationVideo.m/.h`, `AccioMesuresVideo.h`, `AccioVueFlux.m` |
| Interface et statistiques historiques | `AccioAccueil.m`, `AccioEcranSession.m`, `AccioParametresSession.h` |
| Anneaux diagnostiques et précision | `BureauDiag.h`, `BureauServices.m` |
| Cœur natif iOS | `BuildScripts/Punktfunk/accio.patch`, `source.json`, wrapper et tests ABI |
| Moteur PC | `moteur-natif/accio.patch`, `source.json` du compagnon |
| Export PC | `src/diagnostic.rs`, `src/coeur.rs` |
| Tests et compilation | `BuildScripts/test-video-pipeline.py`, `test-diagnostic.py`, géométrie, workflows de PR |

Les deux recettes gardent la révision amont indiquée en section 2. Elles enregistrent
l'arbre préparé et le SHA-256 du patch ; `prepare.py` refuse une divergence. Aucun changement
de moteur n'est livré seulement dans un checkout de laboratoire. L'ABI 87 du client est
un contrat interne de bibliothèque, pas une nouvelle version du protocole réseau.

La CI iOS est activée sur les PR vers `main` pour compiler et produire une IPA non signée
de vérification. La publication SideStore reste conditionnée à `refs/heads/main`.
Les PR sont destinées à être relues et testées. La fusion de la PR iOS dans `main`, après
validation des contrôles, publie la version 0.17.4-alpha dans la source SideStore pour
permettre les essais sur appareil, conformément à la demande de publication reçue ensuite.

## 10. Vérifications et limites réellement rencontrées

| Vérification | Résultat et portée |
| --- | --- |
| Analyse des cinq JSON | Réussie ; recouvrements signalés, aucun ratio d'affichage non justifié |
| Analyseur vidéo v2 | Réussi : durées pondérées, sessions distinctes, doublons, fenêtres ABR répétées, valeurs inconnues et JSON fini |
| Histogrammes C de production | Réussis : valeurs inconnues, non finies, longues durées, précision, quantiles bornés |
| Présentation, 16 scénarios analytiques | Réussis : 60/100/120 images/s, 60/120/VRR, inactivité, retard, pixels prêts, déduplication et ordre des callbacks |
| Fenêtre de réception extraite du code réel | Réussie : activité, silence et reprise après longue pause |
| Diagnostic C portable | Réussi ; tests Foundation de stockage/concurrence à exécuter sur macOS |
| Moteur PC, banc portable | 54 tests réussis, Clippy Rust 1.96 sans avertissement ; sources réelles ou méthodes extraites, appels plateforme doublés |
| Compagnon, diagnostic | 9 tests réussis, Clippy Rust 1.91.1 sans avertissement |
| Contre-épreuves PC | Cinq échecs reproduits avant correction : deux PTS, crédit, minuterie, preset sur retards isolés |
| Sonde native | Deux nouveaux scénarios passent : plafond, rampe, overrides et modes explicites |
| Régulateur natif | 285 tests fonctionnels réussis, trois ignorés amont ; un benchmark temporel échoue sous compilation concurrente puis passe isolément en 0,72 s, sans changer son assertion |
| Snapshot et FFI | Lecture concurrente/non destructive et contrat FFI testés dans le banc natif Linux |
| Récupération asynchrone | Huit tests du driver réussis, dont deux contre-épreuves nouvelles qui échouent avant correction |
| Préparation PC | Patch appliqué et arbre vérifié dans deux worktrees, dont un checkout neuf |
| Compilation complète compagnon sous Linux | Bloquée par une référence Windows préexistante à `ecran_virtuel`, avec avertissements préexistants documentés ; aucun succès Windows déduit de ce banc |
| SDK Apple et essais physiques locaux | Indisponibles : aucune exécution iPhone, GPU Windows ou calibration HDR revendiquée |

Le banc natif Linux du client utilise les sources de production dans un workspace réduit
aux membres nécessaires ; les versions des dépendances restent celles du lock original.
Il ne remplace ni la résolution du workspace Windows complet ni la compilation iOS.
Les détails de CI associés aux commits font foi pour la compilation sur les plateformes
réelles ; leur simple ajout au workflow ne signifie pas qu'ils ont déjà réussi.

Commandes locales reproductibles depuis la racine iOS :

```sh
python3 docs/enquete-fluidite/analyser-diagnostics.py
python3 docs/enquete-fluidite/analyser-diagnostics.py --self-test
python3 BuildScripts/test-video-pipeline.py
python3 BuildScripts/test-diagnostic.py
python3 BuildScripts/generer-projet.py --verifier
git diff --check
```

Sur macOS, exécuter aussi les tests CoreMedia et géométrie puis le workflow `IPA Accio PC`.
Sur Windows, le workflow compagnon construit le moteur, le worker et le compagnon, puis
exécute les tests de cadence, AU et diagnostic ajoutés. Les tests logiques ne remplacent
pas un essai du chemin matériel NVIDIA, AMD ou Intel.

## 11. Protocole coordonné de cinq minutes

Utiliser le client et le moteur issus des deux PR, puis noter leurs commits. Conserver la
même résolution, le même réseau et le même contenu pendant la comparaison. Noter l'heure
de début et le plafond de débit. Exporter le diagnostic **à la fin des cinq minutes**, avant
que l'anneau ne remplace les premières fenêtres. L'enregistrement de l'écran de l'iPhone
peut modifier sa charge ; une vidéo externe est préférable pour valider la cadence physique.

| Temps | Action | Ce que cela permet de vérifier |
| --- | --- | --- |
| 0:00–0:40 | Connexion, puis bureau immobile avec texte fin | Temps de première présentation, formats négociés/réels, sonde bornée, affinage puis repos sans fausse alerte |
| 0:40–1:40 | Défilement régulier d'une page et déplacement continu d'une fenêtre | Réception/décodage/présentation appariés, texte en mouvement, coût GPU, remplacements après décodage |
| 1:40–2:40 | Mouvement soutenu reproductible, puis arrêt net de dix secondes | Stabilité de la cible, motif des baisses, reprise après mouvement, silence correctement mesuré |
| 2:40–3:20 | Rotation, zoom, interaction avec les menus puis retour au bureau | Orientation, aperture, proportions, coordonnées du pointeur et disponibilité de main |
| 3:20–3:50 | Passer brièvement en arrière-plan, revenir sur un bureau immobile | Reprise sans dépendre d'un nouveau mouvement ; aucun ancien callback ne valide la première image |
| 3:50–4:40 | Reprendre exactement le mouvement soutenu | Récupération du débit et comparaison avec le passage précédent, sans modifier plusieurs réglages à la fois |
| 4:40–5:00 | Arrêt du mouvement, capture du texte puis export diagnostique coordonné | Qualité au repos, fin des affinages, derniers acquittements et état du contrôleur |

La vérification 60/120 Hz se fait en répétant la même séquence avec la cadence appropriée,
pas en mélangeant deux sessions dans une moyenne. Sur un écran 60 Hz recevant 120 images/s,
des remplacements de pixels sont attendus ; il faut juger la fraîcheur et la régularité des
60 présentations possibles. Sur une source immobile, un petit nombre d'images n'est pas un
défaut de fluidité.

### Critères à examiner ensemble

1. Aucun `vreset` automatique motivé par un identifiant de surface ou par `disp_fps`.
2. Aucun passage systématique P4→P1 après deux secondes avec seulement des retards isolés.
3. Les AU complets, fragments et types d'images ont des compteurs distincts ; les 240 Hz
   de la source ne sont pas présentés comme une consigne de flux à 240 images/s.
4. Chaque baisse importante se relie à une fenêtre native fraîche, sa demande, l'acquittement
   hôte et les charges utiles PC. Un simple `link_mbps` ne suffit pas à l'expliquer.
5. Après une perturbation, le débit peut remonter sans veto d'encodage distant fondé sur
   `chain_us=0` ou sur l'attente de publication. Les vrais contrôles réseau restent actifs.
6. La file de pixels reste bornée ; les délais de décodage et de présentation ne dérivent
   pas durablement. Un pic isolé est rapproché de l'événement et de l'image atypique.
7. Le texte, les noirs, les blancs, l'orientation et le pointeur restent corrects. Le HDR
   exige une mire PQ/HLG 100/203/1000 nits comparée au lecteur système à luminosité égale.

Pour attribuer un défaut persistant sans multiplier les demandes, conserver : l'export
iOS, l'export compagnon des mêmes cinq minutes, la scène précise et l'heure du défaut,
ainsi qu'une capture/vidéo si le défaut est visuel. Le nouveau rapport contient les lignes
de débit et de cadence auparavant filtrées. En cas de rotation pendant l'essai, les fichiers
source sont `moteur-sortie.log` et `moteur-sortie.log.1` dans
`%ProgramData%\Accio PC\Socle\Moteur\` ; le mode autonome écrit
`%LOCALAPPDATA%\Accio PC - Autonome\autonome.log`.

## 12. Portée universelle et points encore à établir

La logique n'est pas calibrée sur l'iPhone 15 Pro Max ni sur la RTX 3070. Les capacités
matérielles, les formats négociés et la cadence du système gouvernent les choix. Pour
qualifier la couverture, il reste à exécuter la séquence sur un appareil A12 à 60 Hz et un
appareil ProMotion, puis sur NVIDIA, AMD et Intel, en local et sur une liaison distante
variable. Il faut aussi vérifier économie d'énergie, chauffe, écran externe si utilisé,
SDR 8/10 bits, 4:2:0/4:4:4 proposé et HDR réellement disponible.

Les risques matériels principaux sont l'orientation Core Image, les conversions de plage
et de couleurs, la luminance HDR, le coût GPU et le comportement de la cadence variable.
Les changements les rendent observables ; ils ne remplacent pas les mesures physiques.
Une compilation réussie ne suffit pas à affirmer une fluidité parfaite sur toute cette
matrice. Le dossier fournit les preuves acquises, les correctifs reproductibles et les
observations exactes nécessaires pour trancher le reste.
