# Nouveautés d'Accio PC

Une section par version publiée, la plus récente en tête. Son titre est la version (`0.x.y-alpha`) ; son texte devient « Quoi de neuf » dans SideStore et les notes de la publication GitHub. Le workflow refuse de publier une version déjà publiée.

## 0.17.27-alpha

- La Dynamic Island et l’écran verrouillé affichent « Session ouverte » sans compteur. Le voyant passe du vert à l’orange si la connexion reste à vérifier.
- Si vous autorisez les notifications, Accio PC vous prévient cinq minutes avant la déconnexion automatique. Rouvrez l’app pour garder la session ouverte.

## 0.17.26-alpha

- Dans la Dynamic Island dépliée et sur l’écran verrouillé, seuls l’état de la session et le temps utile s’affichent, sur une même ligne.
- Quand plusieurs activités se partagent la Dynamic Island, la flamme est centrée dans sa bulle.

## 0.17.25-alpha

- Retrouvez votre session depuis l’écran verrouillé ou la Dynamic Island. Quand vous quittez Accio PC sans vous déconnecter, un décompte indique le temps restant avant la déconnexion automatique.
- Si SideStore vous le demande, conservez les extensions pour afficher l’activité en direct. Sans l’extension, vous pouvez toujours vous connecter au PC.

## 0.17.24-alpha

- Dès le premier écran, scannez le QR code du PC ou saisissez son code à 12 caractères sans utiliser la caméra.
- Une fois le PC associé, connectez-vous immédiatement ou retrouvez-le plus tard dans « Mes PC ».
- Si la connexion est interrompue après l’association, vous pouvez réessayer sans saisir de nouveau code.

## 0.17.23-alpha

- Dégradés plus réguliers sur l’accueil, les illustrations et les animations de connexion.
- Contours et commandes de session ajustés à la densité de l’écran.

## 0.17.22-alpha

- Le clavier et la rédaction restent ouverts au retour dans l’app. L’image se recadre selon la place disponible.
- Quand vous terminez une session depuis le PC, l’iPhone confirme sa fermeture par le même retour haptique que lors d’une déconnexion depuis l’app.
- Le réglage des rapports automatiques précise ce que reçoit le développeur et comment arrêter le partage.

## 0.17.21-alpha

- Le foyer actualise l’état d’« Accès partout » au retour des réglages.
- Au retour dans l’app, les images ignorées en arrière-plan ne sont plus comptées comme des pertes réseau.
- Le menu de session reste accessible pendant la rédaction. Le clavier se ferme en arrière-plan et le brouillon est conservé.
- « Choisir une fenêtre » affiche les fenêtres du PC jusqu’à votre choix. Les raccourcis des onglets et la commande Annuler sont disponibles séparément.
- La phrase de secours est protégée par Face ID ou Touch ID.
- Les messages de connexion, de collage et d’envoi de diagnostics ont été clarifiés. Le partage automatique est facultatif.

## 0.17.20-alpha

- Les réglages « Écran diffusé » et « Qualité maximale » du compagnon PC s’appliquent à l’ouverture de la prochaine session.

## 0.17.19-alpha

- Quand tu choisis « Terminer la session » sur le PC, l’application revient à « Mes PC » sans afficher l’erreur -10.

## 0.17.18-alpha

- Une image prête peut profiter d’un rafraîchissement arrivé pendant la préparation de la précédente.
- À partir d’iOS et d’iPadOS 18, l’application demande un affichage plus rapide quand le temps de rendu le permet.

## 0.17.17-alpha

- L’affichage réutilise les textures vidéo sur iOS et iPadOS 26 et versions ultérieures.
- Le diagnostic allège le travail à chaque image et distingue l’attente du processeur graphique du temps de rendu.

## 0.17.16-alpha

- Après une pause de réception, le rendu peut reprendre dès la première image décodée si l’écran et le GPU sont disponibles.
- Le diagnostic mesure aussi le temps passé en file avant le décodage des images affichées.

## 0.17.15-alpha

- Quand une image arrive entre deux rafraîchissements, l’app peut lancer son rendu immédiatement si le temps restant le permet.
- Le diagnostic indique combien de ces images sont réellement affichées.

## 0.17.14-alpha

- L’affichage vidéo se cale sur le prochain rafraîchissement de l’écran. La préparation des images se fait hors du fil qui traite les gestes.
- Le diagnostic mesure le temps d’attente d’une surface vidéo et les rafraîchissements survenus pendant le rendu.

## 0.17.13-alpha

- Quand deux images arrivent ensemble, l’app peut les afficher sur deux rafraîchissements successifs. Après une pause, elle privilégie la plus récente.
- Le diagnostic conserve les mesures de fluidité et distingue les interruptions de réception des pauses d’affichage. Une app inactive ne déclenche plus d’alerte de blocage vidéo.

## 0.17.12-alpha

- À 120 Hz, le rendu dispose d’une surface pour préparer l’image suivante pendant que l’écran termine les précédentes.
- À 60 images/s sur un écran 120 Hz, l’app peut présenter plus tôt une image arrivée entre deux rafraîchissements.
- Le diagnostic distingue les intervalles longs et les images écartées après leur envoi à Metal.

## 0.17.11-alpha

- L’affichage libère immédiatement les surfaces inutilisées pour réduire le risque de blocage en session.
- Le diagnostic conserve la trace d’une interface figée même après une relance intermédiaire sans vidéo.

## 0.17.10-alpha

- Une image décodée juste après le début du rafraîchissement peut encore être affichée pendant ce cycle si le temps de préparation le permet.

## 0.17.9-alpha

- Le défilement à deux doigts conserve la vitesse du geste au relâchement. L’inertie suit la cadence de la session et de l’écran.
- Le diagnostic distingue le défilement sous les doigts de sa poursuite après le geste.

## 0.17.8-alpha

- Retour au rendu direct de Metal pour corriger la baisse de fluidité de la 0.17.7.
- Le diagnostic conserve les délais de présentation et de réponse au toucher.

## 0.17.7-alpha

- L’image du bureau est choisie au dernier moment, quand l’écran est prêt à la recevoir.
- Le diagnostic distingue l’attente de la surface vidéo et le délai d’affichage.

## 0.17.6-alpha

- Le son conserve les blocs reçus en rafale et adoucit les coupures.
- Au retour dans l’appli, le bureau peut réapparaître sans attendre un mouvement de souris.
- Le diagnostic distingue les pauses de réception de l’attente avant décodage.

## 0.17.5-alpha

- Le zoom garde les détails du bureau, y compris en portrait.
- Sur le Wi-Fi de la maison, la connexion directe est essayée en premier.
- Meilleure récupération après une perte vidéo ou un retour dans l’appli.
- Le diagnostic inclut les mesures du test en cours.

## 0.17.4-alpha

- Nouveau rendu vidéo synchronisé avec l’écran, avec décodage séparé des gestes et des contrôles.
- Supprime les recréations automatiques de l’image déclenchées par l’ancien compteur d’affichage.
- La synchronisation est désormais automatique : le réglage « Image régulière » est retiré.
- Les sondes réseau sont limitées en fonction de la qualité choisie, y compris en mode données.
- Diagnostic enrichi : débit et raisons de ses variations, décodage, présentation, files d’attente et chronologie des ralentissements.

## 0.17.3-alpha

- Chaque image du PC s’affiche dès qu’elle est prête : fin des clignotements et des accrocs.
- L’image complète un peu floue au début n’est plus signalée comme un problème : le PC l’affine en moins d’une seconde.

## 0.17.2-alpha

- Corrige l’image qui se figeait ou clignotait par moments, surtout sur un bureau immobile.

## 0.17.1-alpha

- Corrige le code -3 lors de la reconnexion après vérification de l’identité du PC. L’appairage est conservé.

## 0.17.0-alpha

- Sécurité post-quantique : chaque connexion à vos PC résiste aux futurs ordinateurs quantiques, sans aucun réglage. Un PC non protégé est refusé, avec un message clair.
- Mettez d’abord à jour le compagnon du PC : un ancien compagnon refuse cette version.
- Associer un PC par QR code ou par code manuel ne fait plus jamais circuler le secret.
- Nouveau téléphone : « J’ai changé de téléphone » retrouve vos PC sans QR code, grâce au trousseau iCloud ou à votre phrase de secours.
- Phrase de secours de 12 mots, facultative, proposée après une première session (Réglages, Sécurité).
- Appareil perdu : retirez-le de tous vos PC depuis Réglages, Mes appareils. Il ne peut plus y revenir sans le code du PC.
- Le pointeur est dessiné par l’iPhone et suit le doigt sans attendre l’image du PC.
- Diagnostic : mesure le rythme réel des images affichées et les accrocs que voit l’œil.

## 0.16.3-alpha

- AV1 : quand l’iPhone (15 Pro, 16, 17 et plus récents) et la carte graphique du PC le permettent, l’image passe en AV1, un peu plus nette au même débit. Sinon HEVC, comme avant.
- Débit adapté au réseau : quand le réseau faiblit, l’image baisse un peu au lieu de saccader ou de se figer. Le plafond reste le réglage « Qualité maximale », 6 Mb/s en mode données.
- « Format vidéo » : « Automatique » devient le choix recommandé.

## 0.16.2-alpha

- Sur un Wi-Fi qui bloque Tailscale (école, entreprise, hôtel), l’accès partout passe seul par les données mobiles au bout de quelques secondes.
- Une image figée se répare seule en 2 secondes, sans déconnexion.
- Diagnostic : les images que l’iPhone saute en arrière-plan ne comptent plus comme des pertes réseau, et une même alerte n’envoie plus de rapport toutes les 2 minutes.

## 0.16.1-alpha

- Diagnostic : repère les gestes qui n’arrivent plus au PC ; plus de fausse alerte sur le nombre d’images quand le bureau bouge peu.
- Chaque rapport donne le commit exact de l’appli.
- Texte net : quand l’iPhone sait la décoder, l’image arrive en couleur complète (4:4:4), sans franges violettes ou vertes.
- Le pointeur suit mieux : le PC garde sa carte graphique à pleine vitesse pendant la session.

## 0.16.0-alpha

- Secouer l’iPhone ouvre « Signaler un problème » : capture de l’écran, note, puis envoi au PC.
- Le journal de diagnostic tourne toujours : plus de « Mode diagnostic » à activer.
- Le diagnostic repère aussi l’image moins fluide que demandé, l’image complète trop compressée, un retour lent dans l’appli, une recherche des PC lente et un passage Local / Accès partout qui perd des PC.

## 0.15.2-alpha

- Diagnostic : plus de fausse alerte « relais » quand la session passe par le Wi-Fi, ni pour la pause normale de la vidéo en arrière-plan.

## 0.15.1-alpha

- Retour dans l’appli : l’image du PC revient sans écran noir et ne déborde plus en bas.
- Le son de la session attend la première image.
- « Tout sélectionner » et « Annuler » fonctionnent sur un PC en AZERTY.
- « Garder en tête » passe avant une session restée ouverte sur un autre PC.

## 0.15.0-alpha

- Code de l’appli renouvelé, avec conservation des réglages, des PC associés et des gestes.
- Barre du clavier virtuel : icônes du système.

## 0.14.0-alpha

- Nettoyage des anciens composants de connexion et des noms affichés, avec conservation des réglages et des PC associés.
- Ajout par adresse raccordé à l’association sécurisée par code Accio PC.
- Test du réseau effectué auprès du compagnon sélectionné.

## 0.13.9-alpha

- Correction de l’image étirée lorsque l’écran du PC n’a pas les mêmes proportions que l’iPhone, avec conservation du placement de la souris et du zoom.
- Les modes d’écran disponibles sont synchronisés avec le PC et confirmés avant la connexion.

## 0.13.8-alpha

- Correction du PC affiché hors ligne à l’extérieur lorsque son adresse distante n’avait pas encore été enregistrée sur l’iPhone.

## 0.13.7-alpha

- Sessions iOS exclusivement Punktfunk, avec conservation des gestes et des réglages actuels.
- Retrait des anciens tests réseau à la fermeture d'une session Punktfunk.

## 0.13.6-alpha

- Accès distant Punktfunk adapté aux ports du compagnon et aux configurations comportant plusieurs PC.

## 0.13.5-alpha

- Le PC ouvert reste en tête après déconnexion, jusqu’au prochain choix de PC ou changement manuel d’épinglage.

## 0.13.4-alpha

- Le dernier PC utilisé reste en tête après déconnexion lorsqu’il répond sur le réseau local, même si Tailscale dessert un autre PC.

## 0.13.3-alpha

- Correction du message « Applis du PC indisponibles » à la réouverture de l’application.

## 0.13.2-alpha

- Correction des adresses utilisées pour retrouver le PC et fermer une session native.
- Les diagnostics peuvent être envoyés même si le presse-papiers ne répond pas.

## 0.13.1-alpha

- Le code d’association retrouve maintenant le compagnon Punktfunk sur le réseau local.

## 0.13.0-alpha

- Première version de test avec le moteur Punktfunk et le compagnon Windows.
- Connexion chiffrée renforcée, interfaces et commandes conservées.
- iOS 17 minimum. Premier essai sur le réseau local, en mode Tel quel.

## 0.12.0-alpha

- Réglages › Écran du PC : pour chaque PC, choisis ce que fait son écran pendant une session, d'après quatre schémas. Par défaut, il est éteint et se rallume à la fin.
- Côte à côte, Même image et Tel quel demandent Accio PC sur le PC : grisés pour l'instant.

## 0.11.5-alpha

- Accès partout : plus aucun journal envoyé à Tailscale, et plus de lien de connexion dans les diagnostics.
- Après « Se déconnecter de Tailscale », la reconnexion garde le nom de cet iPhone dans Tailscale.

## 0.11.4-alpha

- Rien de visible : le dernier avertissement du compilateur est corrigé.

## 0.11.3-alpha

- Rien de visible : l'appli compile sans aucun avertissement. Les fonctions d'iOS dépréciées sont remplacées, dont celle qui lit le certificat du PC à la connexion.

## 0.11.2-alpha

- Réglages › Apparence : Comme l'iPhone, Claire ou Sombre.
- Mes PC : à l'ouverture, chaque foyer prend son état en fondu au lieu de s'embraser avec tous les autres.
- En faisant défiler, le haut de l'écran se fond dans le fond de la page : plus de bande grise sous l'heure. La flamme de la recherche ne descend plus sur la liste.
- Rangées : le bouton a la taille de son mot, ⋯ s'écarte du bord.
- Appairage : plus de deuxième flamme au milieu de l'écran, au-dessus de la carte.

## 0.11.1-alpha

- Mes PC : le bouton du PC en tête est dans l'axe de son foyer et de son nom, ⋯ à côté.

## 0.11.0-alpha

- Mes PC : ton PC prend la page. Son foyer en grand au milieu, sa lueur éclaire l'écran sur le sombre de l'âtre ; en dessous, son bouton et ⋯. Les autres PC passent en rangées compactes, regroupées par section.
- Le PC en tête : celui de la session ouverte, sinon le dernier utilisé qui répond. ⋯ › « Garder en tête » le fixe.
- La lueur suit le feu : elle s'ouvre quand le PC s'allume, baisse derrière le mur, s'éteint avec la braise. Quand un autre PC prend la tête sous tes yeux, son foyer glisse jusqu'en haut.
- En paysage, le PC en tête à gauche et les autres à droite. Avec un très grand texte, les rangées redeviennent des cartes.

## 0.10.0-alpha

- Accès partout se prolonge depuis l'appli, sans passer par la console de Tailscale. Les 14 derniers jours, l'appli prévient à l'ouverture ; « Prolonger » reconnecte cet iPhone en un bouton, sans couper la session.
- Réglages › Accès partout : « Valable jusqu'au » donne la date de l'iPhone et celle du PC, et permet de prolonger à tout moment.

## 0.9.0-alpha

- Souris : le curseur suit le doigt exactement, comme dans Chrome Remote Desktop, sans accélération ni retard au début du geste. Un simple appui ne le déplace plus.
- Zoomé, l'image suit le curseur tel que l'image le montre : il reste au milieu au lieu de flotter autour. En portrait, elle ne monte et ne descend plus tant que le bureau tient dans la hauteur, et ne montre plus les bandes noires.
- Pincement : le zoom suit les doigts à chaque instant et démarre plus tôt.

## 0.8.3-alpha

- La lueur du foyer (page « Accès partout », cartes de message) s'affiche tout de suite derrière le foyer, sans passer d'abord par le coin en haut à gauche.

## 0.8.2-alpha

- Page « Accès partout » : plus de flamme à côté de l'interrupteur pendant une mise en pause ou une réactivation ; le titre le dit déjà.

## 0.8.1-alpha

- Page « Accès partout » : le foyer en tête reprend sa taille et sa place, au centre au-dessus du titre.

## 0.8.0-alpha

- Accès partout repensé : une page à lui, dans les réglages. Le foyer dit l'état : derrière son mur, seulement à la maison ; allumé, partout.
- Première connexion en trois étapes, et la page de Tailscale s'ouvre dans l'appli : elle se ferme seule une fois connecté.
- PC relié, liaison directe ou par relais, compte, date de la prochaine reconnexion. Aucun PC trouvé : ce qu'il reste à faire sur le PC, et « Chercher à nouveau ».

## 0.7.2-alpha

- Coller de l'iPhone vers le PC : le texte part par tous les chemins à la fois (même réseau, accès partout) et le plus rapide l'emporte. Plus d'attente puis de fenêtre d'erreur quand l'accès partout tarde.
- « Collé sur le PC » reste en haut le temps de le lire, comme « Copié sur l'iPhone ».
- Presse-papiers vide : iOS ne demande plus l'autorisation. Collage refusé par iOS : un bouton ouvre les réglages pour l'autoriser une fois pour toutes.

## 0.7.1-alpha

- Un message qui arrive pendant qu'une fenêtre attend ta réponse s'affiche une fois celle-ci fermée, au lieu de la recouvrir ou de se perdre.
- Ajout d'un PC : « PC déjà dans la liste » s'affiche tout de suite ; le test du réseau ne se lance plus que si le PC ne répond pas.

## 0.7.0-alpha

- Messages en cartes de verre : en bas de l'écran, avec le foyer du PC, ce qui s'est passé puis quoi faire. Glisser vers le bas les ferme.
- Un bouton pour agir tout de suite : « Réessayer », « Reconnecter » après une coupure, « Modifier l'adresse » quand un PC est introuvable.
- Appairage : le code en grand. Diagnostic, test du réseau, données consommées : une ligne par information.
- Les fenêtres d'iOS restent pour confirmer une action définitive ou saisir un texte. Messages brefs de la session en capsule.

## 0.6.0-alpha

- Animations harmonisées : plus aucun rebond, un message d'erreur attend la fin de l'animation qui l'annonce, une fenêtre d'attente ne clignote plus.
- Messages d'erreur réécrits : ce qui s'est passé, puis quoi faire, en français partout (appairage, ajout d'un PC, connexion).
- Presse-papiers de l'iPhone vide : un message bref plutôt qu'une fenêtre.

## 0.5.2-alpha

- Réglages : section « Mode Jeu » (iOS 18 et plus). iOS le gère seul ; la ligne dit quand le garder (jouer à la manette, AirPods) et où l'éteindre pour le bureau seul.

## 0.5.1-alpha

- Tirer pour rafraîchir : la flamme se construit et se défait avec le doigt. Une braise s'allume, la flamme en monte et se réchauffe, son cœur s'ouvre en dernier ; immobile, elle vit. Pleine, elle s'embrase ; après la recherche, elle s'éteint dans un filet de fumée.

## 0.5.0-alpha

- Mes PC : tirer la liste vers le bas cherche les PC à nouveau. La roue se remplit avec le geste ; pleine, une petite flamme s'y allume avec un léger retour haptique.
- Après un changement de l'accès partout, les briques tombent ou se posent sous tes yeux, puis la bulle du foyer s'ouvre seule pour dire ce que ça veut dire.
- Écran de connexion : l'aide « Bouton rond : menu · 3 doigts : clavier » est retirée.

## 0.4.4-alpha

- « Mes PC » en paysage : la liste défile jusqu'au bout, la dernière carte n'est plus cachée sous « Ajouter un PC ».
- Un PC ne s'affiche plus « Hors ligne » juste après une déconnexion, un changement de réglage ou un retour dans l'appli : seulement s'il ne répond vraiment plus.
- Accès partout : pendant une mise en pause, une réactivation ou une déconnexion du compte, un chargement s'affiche jusqu'à ce que le nouvel état soit confirmé.

## 0.4.3-alpha

- Diagnostic hors de chez toi : « Même réseau : non testé (autre réseau) ».

## 0.4.2-alpha

- Le diagnostic teste l'accès partout et le même réseau à chaque fois, même avec l'accès partout en pause, et affiche le résultat de chacun.

## 0.4.1-alpha

- Correctif : un PC appairé ne passe plus pour « non appairé » après avoir été repéré sur le même réseau.

## 0.4.0-alpha

- Le presse-papiers et les rapports vérifient l’identité du PC et du téléphone, sur le réseau local comme avec l’accès partout. La mise à jour du service PC est nécessaire.
- La clé d’appairage du téléphone passe dans le trousseau iOS.

## 0.3.2-alpha

- Correctif : avec l'accès partout en pause, « Déconnecter le PC… » et l'envoi d'un diagnostic passent aussi par le réseau local.

## 0.3.1-alpha

- Correctif : avec l'accès partout en pause ou coupé, un PC du même réseau n'apparaît plus « Hors ligne ».

## 0.3.0-alpha

- Réglages › Accès partout : l'interrupteur met l'accès partout en pause ou le réactive tout de suite, sans se reconnecter.
- « Se déconnecter de Tailscale » est à part, pour quitter le compte.
- Foyer entouré du mur : la bulle propose « Réactiver » quand l'accès partout est en pause.

## 0.2.0-alpha

- Écran « Mes PC » refait : une carte par PC, avec un gros bouton pour ce qu'on peut faire maintenant (« Se connecter », « Reprendre », « Réveiller », « Appairer »).
- Sections « Disponible », « Hors ligne » et « À appairer », masquées quand elles sont vides.
- Foyer entouré d'un mur de briques : PC accessible seulement sur le même réseau. Toucher le foyer l'explique.
- Bouton ⋯ ou appui long sur une carte : Renommer…, Dépannage, Retirer ce PC… et, selon le cas, Ouvrir une appli et Déconnecter le PC….
- « Renommer… » : le nom reste sur cet iPhone.
- PC pas encore trouvé : « Connexion… », puis la connexion part dès qu'il répond (✕ pour arrêter).
- « Ajouter un PC » en bas de l'écran.
- « Accès partout » remplace « Accès à distance » dans les réglages.

## 0.1.2-alpha

- Menu du bouton rond : « Clavier direct » (chaque touche part tout de suite) et « Rédiger… » (tu écris et corriges sur l'iPhone, puis tu envoies) remplacent « Clavier » et « Écrire… ».

## 0.1.1-alpha

- Menu du bouton rond : « Coller de l'iPhone » tient en entier sur deux lignes, même en grand texte (il était coupé).

## 0.1.0-alpha

Première version numérotée.

- Menu du bouton rond refait : Clavier, Écrire et Coller depuis l'iPhone en tête, les touches du PC sur une rangée, « Vers l'iPhone » pour copier la sélection ou le presse-papiers, les raccourcis Windows dans un sous-menu.
- Réglages de la session dans une feuille, avec des interrupteurs : son, orientation, image, mode données, bouton à gauche, barre de touches.
- Ouverture d'un PC : son foyer s'envole jusqu'à l'écran de connexion.
- Déconnexion : le même chemin à l'envers. Le feu ne s'éteint qu'une fois la session fermée sur le PC.
- À la déconnexion, seule la ligne du PC quitté réagit.
- Correctif : l'image du PC ne réapparaît plus après une déconnexion en paysage.
