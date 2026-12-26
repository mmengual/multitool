# Feuille de route

Quatre outils à ajouter à Multitool. On les fait un par un, du plus simple au plus
risqué, et chaque section se complète au fur et à mesure.

## Ordre proposé

| # | Module | État | Pourquoi à cette place |
|---|---|---|---|
| 0 | Socle modules | fait | Prérequis : le popover d'origine (Settings / Stats / Info) ne tenait pas quatre outils de plus. |
| 1 | Clipboard | fait (v1) | APIs publiques et stables, aucune nouvelle permission, périmètre clair. |
| 2 | Processus & ressources | en cours | Diagnostic du poste et éléments de démarrage. Lecture seule d'abord, actions ensuite. Quelques données demandent des droits admin. |
| 3 | Menu Bar | en cours | Pas d'API publique pour gérer les icônes des autres apps : le module règle les interrupteurs par app de macOS 27, par un outil signé Developer ID. À revérifier à chaque version de macOS. |
| 4 | Screenshot | en cours | Le plus gros chantier, et le plus personnel. Réutilise la sélection de zone et ScreenCaptureKit déjà présents. |
| 5 | Partage | en cours | Module existant, repris pour Meet et Teams sur macOS 27 : sortie visible (la « scène »), choix des apps partagées, puis partage des apps suivies au focus. |
| 6 | Anti-veille | en cours | Remplace Amphetamine pour laisser tourner les sessions Claude Code. Capot ouvert d'abord, sans droits admin, capot fermé ensuite, par le helper. |

---

## 0. Socle modules (fait)

Objectif : pouvoir ajouter un outil sans toucher aux autres.

Réalisé le 4 novembre 2026 : un dossier par module, `Core/` pour les réglages, les
raccourcis globaux (`HotKeyCenter`) et les autorisations, une fenêtre de réglages
à navigation latérale (une page par module, sur le modèle de Koden), un popover
réduit à l'accès rapide, l'interface au design system Orbe. Voir le README.

- Un dossier par module sous `Sources/Multitool/` (ex. `Clipboard/`, `Processes/`),
  et un dossier `Core/` pour ce qui est partagé.
- Chaque module s'active ou se désactive dans les réglages, et ne démarre rien
  (event tap, timer, observateur) quand il est coupé.
- Le popover devient une navigation par module, avec les réglages de chaque module
  dans sa propre page.
- Raccourcis clavier globaux centralisés dans `Core/` : le Clipboard et le Screenshot
  en ont besoin, et deux modules ne doivent pas se disputer la même combinaison.
- Les permissions (Accessibilité, Enregistrement de l'écran) sont vérifiées et
  demandées par le socle, module par module.

## 1. Clipboard (façon PastePal) (v1 faite)

Fait dans la v1 : tout ce qui suit, sauf les questions ouvertes. Reste à vérifier
en usage réel le collage direct dans les apps qui filtrent les événements simulés
(certaines apps Electron, les champs de mot de passe).

**Besoin** : retrouver ce qui a été copié, le recoller sans le recopier.

Première version :
- Historique de ce qui est copié : texte, texte enrichi, images, fichiers.
- Un raccourci global ouvre un panneau flottant avec recherche ; Entrée colle
  l'élément dans l'app au premier plan.
- Épingler des éléments pour qu'ils ne sortent jamais de l'historique.
- Limite de taille de l'historique (nombre d'éléments et durée).

À ne pas oublier :
- Ignorer les contenus marqués comme sensibles ou temporaires par les gestionnaires
  de mots de passe (types `org.nspasteboard.ConcealedType` et
  `org.nspasteboard.TransientType`).
- Liste d'apps exclues (1Password, Trousseau…).
- Stockage local dans `~/Library/Application Support/Multitool/`.

Technique : macOS ne notifie pas les changements du presse-papiers, il faut
surveiller `NSPasteboard.changeCount` à intervalle court. Le collage se fait en
simulant ⌘V, ce qui utilise la permission Accessibilité déjà accordée.

Questions ouvertes :
- Faut-il synchroniser l'historique entre plusieurs Mac ?
- Snippets (textes types réutilisables) dans ce module ou plus tard ?

## 2. Processus & ressources : le poste de pilotage du Mac

**Besoin** : l'outil d'admin système du Mac, en version graphique. Voir tout ce qui
tourne et tout ce qui se lance seul, savoir à qui ça appartient, le couper ou le
rétablir, et trouver en quelques secondes ce qui ralentit le poste.

### Deux vues

**Diagnostic** : répondre à « pourquoi mon Mac rame ? » à tout moment.
- État du poste en un coup d'œil : CPU, pression mémoire et swap, débit disque,
  débit réseau, état thermique (bridage), batterie.
- Les plus gros consommateurs par axe (CPU, mémoire, écritures et lectures disque,
  réseau, énergie), regroupés par app : les « Helper » comptent pour l'app qui les
  a lancés.
- Une liste « Anormal » qui explique en clair ce qui cloche, par exemple :
  - un processus au-dessus de 80 % de CPU depuis plusieurs minutes ;
  - une mémoire qui grossit sans redescendre (fuite) ;
  - une pression mémoire haute ou un swap qui gonfle ;
  - un disque saturé en écriture par un seul processus ;
  - un service qui redémarre en boucle (launchd le relance sans cesse) ;
  - une app qui tient la saisie sécurisée et bloque les raccourcis
    (cas d'Arc, le 9 novembre) ;
  - un processus figé ou qui ne répond plus ;
  - le Mac bridé par la chaleur.
- Un historique court (une dizaine de minutes) pour voir les pics passés, pas
  seulement l'instant présent.
- L'icône de la barre des menus signale une anomalie, sans notification intrusive.

**Démarrage** : tout ce qui se lance seul, lisible par un humain.
- Inventaire complet : éléments d'ouverture de session, éléments d'arrière-plan
  déclarés par les apps, LaunchAgents (utilisateur et global), LaunchDaemons.
- Un nom lisible pour chaque élément, avec l'icône de son app :
  1. l'app qui contient l'exécutable (`/Applications/Foo.app/…` → Foo) ;
  2. sinon, l'éditeur qui l'a signé (« Developer ID Application: Google LLC ») ;
  3. sinon, un dictionnaire des libellés connus livré avec Multitool
     (`com.google.keystone.agent` → « Mise à jour Google ») ;
  4. en dernier recours, le libellé brut, nettoyé.
- Pour chaque élément : actif ou désactivé, en cours ou non, PID, dernier code de
  sortie, nombre de relances, ce qu'il consomme, et qui l'a installé.
- Actions : désactiver, réactiver, afficher le fichier dans le Finder, ouvrir
  le plist.
- Repérer les orphelins : un agent dont l'app a été supprimée.

### Ce que macOS permet sans droits administrateur

Mesuré le 15 novembre 2026 sur macOS 27.2 :

| Besoin | Sans droits admin | Avec droits admin |
|---|---|---|
| CPU, mémoire, disque, énergie par processus (`proc_pid_rusage`) | les processus de l'utilisateur, environ 70 % du total | tous |
| Réseau par processus (`nettop`) | oui | oui |
| Services launchd chargés (`launchctl print`) | oui, utilisateur et système | oui |
| Fichiers LaunchAgents et LaunchDaemons | lecture oui | lecture et écriture |
| Éléments d'arrière-plan (`sfltool dumpbtm`) | oui | oui |
| Désactiver un agent de l'utilisateur (`launchctl disable gui/…`) | oui | oui |
| Désactiver un agent global ou un daemon (`launchctl disable system/…`) | non | oui |

Conséquence : la vue Diagnostic et l'inventaire marchent sans rien demander.
Seuls les compteurs des processus système et la désactivation des daemons
demandent le mot de passe. Première approche : demander le mot de passe au moment
de l'action, par la fenêtre standard de macOS. Un helper privilégié permanent
(`SMAppService.daemon`) seulement si ça devient pénible.

### Découpage

1. **Diagnostic, lecture seule** (fait le 15 novembre 2026, à éprouver) : état du
   poste, gros consommateurs par axe, liste « Anormal », historique court, origines
   douteuses, service de lecture privilégié. Fenêtre dédiée, résumé dans le popover,
   icône de la barre des menus teintée en cas d'anomalie.
2. **Démarrage, lecture et actions sans mot de passe** (écrit le 3 décembre 2026,
   brief dans `docs/startup-lot1-brief.md`) : inventaire, noms lisibles, état,
   désactiver et réactiver les agents et les éléments d'ouverture de session, journal.
3. **Démarrage, daemons** (écrit le 3 décembre 2026, brief dans
   `docs/startup-lot2-brief.md`) : désactiver et réactiver les daemons tiers derrière
   un cadenas (Authorization Services, helper v3), consommation par service.
4. **Actions sur les processus** : quitter, forcer à quitter, ouvrir le dossier de
   l'exécutable.

Questions ouvertes :
- Seuils des anomalies : valeurs par défaut à ajuster à l'usage.
- Faut-il garder un historique plus long sur disque, pour retrouver le pic d'hier ?

## 3. Menu Bar (icônes cachées affichées dans une bande sous la barre)

> **Lot 6, 24 novembre 2026.** Le masquage par un chevron large (lots 2 à 4,
> décrits plus bas) laissait un vide dans la barre. Il est remplacé par les
> interrupteurs par app de macOS 27 : l'icône est retirée de la barre, qui se
> resserre. Le brief et les mesures sont dans `docs/menubar-lot6-brief.md`. Les
> sections qui suivent gardent l'historique des lots 1 à 4.

**Besoin** : choisir, icône par icône, ce qui reste dans la barre des menus, ce
qui passe dans une barre cachée et ce qui disparaît, sans jamais glisser une
icône à la main. La barre de Maxime est saturée : l'encoche cache déjà des icônes.

Comportement visé :
- Une page de réglages liste toutes les icônes de la barre avec leur application.
- Chaque icône a 2 cases : **Barre cachée** et **Masquée**. Sans case cochée, elle
  reste dans la **barre principale**. Multitool déplace l'icône lui-même.
- La barre cachée est une **bande dessinée par Multitool sous la barre des menus**,
  alignée à droite, sous l'horloge. Elle n'est pas à gauche de l'encoche.
- La bande montre l'icône de l'application, pas l'icône d'état : image fixe, sans
  pastille ni texte. Aucune permission nouvelle.
- Un clic sur une icône de la bande ouvre le vrai menu de l'icône.
- Une icône **Masquée** est évincée comme les autres, et la bande ne la dessine
  pas. Elle reste visible si on ouvre le déroulé natif de macOS à la main.
- La bande s'ouvre de 2 façons, au choix dans les réglages : au clic sur un chevron
  dédié, ou au survol du coin haut droit de l'écran.
- Une fois ouverte, elle reste tant que la souris est dans la barre ou dans la
  bande. Elle se referme dès que la souris en sort.
- L'horloge et le Centre de contrôle restent dans la barre principale : macOS ne
  permet pas de les déplacer.

### Ce que macOS 27 impose

Mesuré le 22 novembre 2026 sur macOS 27.2.1, écran du MacBook seul :

| Constat | Conséquence |
|---|---|
| La barre est dessinée par un seul processus, `MenuBarAgent`. Les icônes n'ont plus de fenêtre propre. | La méthode d'Ice (lister les fenêtres par `CGWindowList`, capturer chaque icône) ne marche plus. |
| L'Accessibilité rend chaque icône visible avec son app, sa position et sa largeur (`AXExtrasMenuBar`). | L'inventaire ne demande aucune nouvelle permission. |
| Quand la place manque, macOS évince les icônes les plus à gauche vers son propre débordement. | Un séparateur de largeur calibrée masque les icônes à sa gauche. |
| Un séparateur trop large est évincé seul et ne masque rien. | Règle prouvée à l'écran : le chevron va de son bord droit au bord droit de l'encoche, moins 48 points pour l'indicateur natif. |
| La fenêtre du chevron suit sa place réelle, et elle est marquée non visible (`occlusionState`) quand macOS l'évince. | Multitool détecte l'éviction du chevron et le rétrécit par pas de 20 points. |
| L'indicateur natif répond à `AXPress`. Son identifiant est `menu-bar-overflow-indicator` fermé et `menu-bar-overflow-indicator-expanded` ouvert. | Multitool ouvre et ferme le déroulé natif, et sait dans quel état il est. Ouvert par `AXPress`, il ne se referme pas seul. |
| Déroulé fermé, les icônes évincées sortent de l'Accessibilité. | Multitool ne peut ni les photographier ni les presser sans ouvrir le déroulé. |
| Déroulé ouvert, une icône évincée accepte `AXPress` : son menu s'ouvre sous sa place réelle, à gauche de l'encoche. `AXCancel` sur le menu le referme. | Le clic relayé depuis la bande est possible. Le menu ne s'ouvre pas sous la bande. |
| Une icône créée dans une barre saturée naît dans le déroulé, donc invisible. | Le chevron doit être amené dans la barre visible à la première activation. |
| Un glisser `⌘` simulé déplace une icône, dans les 2 sens. | C'est le moyen de ranger une icône dans une zone. Le curseur est pris moins d'une seconde. |

Mesuré le 23 novembre 2026 sur macOS 27.2, MacBook à encoche, barre saturée par
des icônes de test (séries A à D) :

| Constat | Conséquence |
|---|---|
| Déroulé ouvert par `AXPress`, une icône évincée est lisible en 30 à 54 ms. Il se referme en 50 à 85 ms. macOS le referme seul quand une app passe au premier plan. | Multitool relit l'état de l'indicateur avant chaque pression. |
| Déroulé fermé, une app évincée perd tout son `AXExtrasMenuBar`. | La bande dessine un cache, rempli déroulé ouvert. |
| Le menu natif d'une icône évincée s'ouvre sous sa place dans le déroulé, à gauche de l'encoche. | Le menu est relu et redessiné sous la bande. |
| Une entrée de menu lue déroulé ouvert se presse déroulé refermé. | Le menu redessiné presse l'entrée réelle. |
| `AXPress` sur une icône sans menu : Google Drive, Slack et Notion répondent, OneDrive l'ignore, Sophos Connect plante. | Jamais d'`AXPress` sur une icône sans menu : clic simulé, déroulé ouvert, curseur remis en place (11 à 25 ms). |
| Les fenêtres et popovers ouverts ainsi s'ancrent à gauche de l'encoche. | Limite acceptée. |
| Avec 32 icônes évincées, le déroulé natif n'en montre que 24. | La bande ne voit que ce que le déroulé montre. |
| Lire les 155 apps lancées une à une prend 2 s, dont 900 ms pour 3 apps qui ne répondent pas. | Lecture en parallèle, apps d'arrière-plan et apps muettes écartées. |

Décisions du 22 novembre 2026 :
- Matin : Multitool pilote le déroulé natif, la bande sous la barre est abandonnée
  (les icônes cachées semblaient hors d'atteinte).
- Soir, après l'essai à l'écran du lot 2 : la bande revient. Le déroulé natif à
  gauche de l'encoche ne convient pas sur une barre saturée, et le clic relayé est
  prouvé. Le déroulé natif reste le mécanisme, la bande en est la façade.
- La bande affiche l'icône de l'application, sans permission Enregistrement de
  l'écran.

### Découpage

1. **Inventaire, lecture seule** (fait) : page de réglages avec les icônes, leur
   app et leur zone actuelle.
2. **Chevron et masquage** (fait) : le chevron séparateur, sa largeur calibrée.
   Corrigés au lot 3 : le chevron né invisible est recréé une fois à droite des
   icônes tierces, la barre masquée ne compte plus comme une éviction, le clic
   ouvre toujours la bande, la page ne montre plus de faux « Multitool ».
3. **Bande** (écrit, essayé le 23/11, brief dans `docs/menubar-lot3-brief.md`) :
   la fenêtre sous l'horloge, les icônes d'application, le clic relayé (menu
   redessiné, menu natif ou clic simulé selon l'icône). Le chevron ouvre la bande,
   le ⌥-clic le déroulé natif. Corrections du lot 2 faites.
4. **Classement** : les 2 cases par icône, Multitool déplace l'icône par glisser
   `⌘` simulé. Une nouvelle icône arrive en barre principale.
5. **Survol** : ouverture par le coin haut droit, fermeture à la sortie de la
   barre et de la bande.

Questions ouvertes :
- Les fenêtres et popovers des icônes sans menu s'ouvrent à gauche de l'encoche.
- Le déroulé natif a une capacité limitée : au-delà, des icônes échappent à la bande.
- Écran externe, sans encoche : aucun masquage aujourd'hui, non testé.
- Identifiant stable d'une icône, nécessaire au classement : l'inventaire numérote
  par position.

## 4. Screenshot (dans l'esprit de Shottr)

**Besoin** : capturer une image ou un animé au raccourci, tout retrouver dans une
galerie par date, annoter, copier d'un ⌘C.

Ce que le code existant apporte déjà :
- `RegionSelector` : sélection d'une zone de l'écran à la souris.
- ScreenCaptureKit et la permission Enregistrement de l'écran, utilisés par
  Region Share.

Décisions du 6 décembre 2026 :
- Screenshot est un module de Multitool, pas une app à part.
- Une fenêtre unique réunit l'historique et l'éditeur, et s'ouvre à chaque capture.
- Tout reste dans la galerie, le fichier n'est écrit qu'à la demande.
- L'animé est enregistré en vidéo, puis exporté en GIF ou en MP4.
- macOS 14 au minimum.
- Multitool n'écrit pas dans les raccourcis de macOS, il prévient quand macOS garde
  un raccourci.

Découpage en 4 lots :
1. Capture d'image, stockage, fenêtre : écrit, à essayer à l'écran.
2. Annotations : rectangle, flèche, ellipse, texte : écrit, à essayer à l'écran. 6 couleurs,
   3 épaisseurs, sélection, déplacement, redimensionnement, annuler et rétablir. Les formes
   vivent dans `edits.json`, l'image aplatie dans `rendered/`, l'original n'est jamais modifié.
3. Enregistrement animé, lecture, export : écrit, à essayer à l'écran. Vidéo H.264 à
   30 images par seconde, sans son, lue en boucle dans la fenêtre. Export MP4 par copie
   du fichier, export GIF par l'encodeur de macOS (ImageIO) à 12,5 images par seconde,
   en 3 largeurs, 60 secondes au plus, avec le poids estimé avant l'export.
4. Montage : écrit, à essayer à l'écran. Rognures au début et à la fin, passages retirés
   au milieu, vitesse de 0,5× à 4× pour tout l'animé, dans une bande de vignettes sous le
   lecteur, avec annuler et rétablir (50 pas). Images par seconde du GIF au choix à
   l'export : 25, 12,5, 10 ou 5 (réglage `screenshot.gifFrameStep`). Le montage vit dans
   `montage.json`, l'animé monté dans `rendered/`, rendu en tâche de fond par
   `AVAssetExportSession`. L'original n'est jamais modifié. La limite de 60 secondes et
   le budget du GIF portent sur la durée montée.

Cadrage détaillé du lot 1 : [docs/screenshot-lot1-brief.md](screenshot-lot1-brief.md).
Cadrage détaillé du lot 2 : [docs/screenshot-lot2-brief.md](screenshot-lot2-brief.md).
Cadrage détaillé du lot 3 : [docs/screenshot-lot3-brief.md](screenshot-lot3-brief.md).
Cadrage détaillé du lot 4 : [docs/screenshot-lot4-brief.md](screenshot-lot4-brief.md).

Mesures du lot 3 sur la mire de `--record-demo` (zone de 640 × 400 points) :
- L'encodeur GIF de macOS n'écrit que ce qui change d'une image à l'autre, et devient
  moins cher au fil des premières dizaines d'images. L'estimation encode donc 3 suites
  de 48 images consécutives, ou tout le GIF s'il en a 144 au plus : écart de 0 % à
  3 secondes et de +4 % à 60 secondes. 8 images isolées donnaient +68 %.
- Mémoire : l'encodeur garde tout le GIF en mémoire jusqu'à l'écrire, environ
  11 octets par pixel et par image. Un GIF de 60 secondes en 640 × 400 faisait monter
  le processus à 2,3 Go. Un budget limite donc largeur × hauteur × nombre d'images à
  90 millions, soit 1 Go de pic environ : les largeurs hors budget sont grisées, et le
  GIF entier quand aucune ne tient. La même démo exporte alors en 66 %, 422 × 264,
  avec un pic de 1,09 Go.

Mesures du lot 4 sur la même mire, enregistrée 20 secondes, avec rognures de 0,5 s,
une coupe de 1 s et la vitesse 2 :
- Un montage de rognures seules, à vitesse 1, est recopié sans réencodage : 0,04 s de
  rendu, débit 1,02 fois celui de l'original. Avec une coupe et la vitesse 2, le rendu
  réencode à 30 images par seconde en 0,66 s.
- L'estimation du GIF monté tombe juste à 10 images par seconde, où le GIF a moins de
  144 images et s'encode en entier. À 25 images par seconde, elle dépasse le poids réel
  de 4 à 6 % selon les essais.

Questions ouvertes :
- Qualité du GIF produit par l'encodeur de macOS, à juger sur un vrai enregistrement.
- Écrire le GIF par morceaux pour lever le budget de 90 millions de pixels, qui
  interdit par exemple le GIF pleine largeur d'une zone de 640 × 400 au-delà de
  28 secondes à 12,5 images par seconde. Le montage le repousse : 60 secondes à 5 images
  par seconde, ou une coupe, ou une vitesse plus haute.
- Cohabitation avec Shottr tant qu'il tient ⇧⌘3 et ⇧⌘4.
- Hors première version : capture de fenêtre, floutage, recadrage.

## 5. Partage

**Besoin** (10 décembre 2026) : partager dans Meet et Teams plusieurs apps choisies, sans
le reste du bureau, depuis un écran de 34 pouces trop chargé pour être partagé entier.

Découpage en 4 lots :
1. Scène visible et ressources : écrit, à essayer à l'écran. La sortie devient une fenêtre
   normale et visible, « Multitool — Scène », que Meet, Teams et Zoom choisissent dans le
   sélecteur de macOS. Elle se gare au bord de l'écran ou revient devant. La zone se trace
   sur l'écran sous le pointeur, et c'est cet écran qui est capturé. Cadence 15 ou
   30 images par seconde, hauteur limitée à 1080 px, 1440 px ou celle de l'écran.
2. Choix des apps partagées : écrit, à essayer à l'écran. L'interrupteur « Limiter aux
   apps cochées » réduit la zone aux fenêtres des apps cochées, à leur place, le reste en
   noir, et l'image entière en noir si aucune n'a de fenêtre. Éteint, toute la zone est
   partagée, comme au lot 1. Cocher, décocher, lancer ou quitter une app cochée change
   l'image sans couper le partage.
3. Apps suivies au focus : écrit, à essayer à l'écran. « Partager des apps » ouvre une
   fenêtre de choix en tuiles. La scène, de taille fixe en 16:9, montre la fenêtre active
   parmi les apps choisies, où qu'elle soit, centrée sur fond noir. Une app non choisie
   passée devant ne change rien. Une fenêtre montrée fermée ou une app quittée fait passer
   à la fenêtre la plus en avant des apps choisies, ou au noir.
4. Apps changées en direct et fenêtre témoin : écrit, à essayer à l'écran. « Apps » change
   les apps d'un partage d'apps sans l'arrêter. « Réduire » envoie la scène derrière les
   autres fenêtres et ouvre une petite fenêtre témoin flottante qui montre ce que voient
   les participants, dans les 2 modes.

Décisions du lot 1 (11 décembre 2026) :
- Abandon de la fenêtre invisible : le sélecteur de macOS 27 ne permet pas de la choisir.
  Une fenêtre hors Mission Control (`.stationary`, `.ignoresCycle`) ne se partage pas, une
  fenêtre normale garée au bord de l'écran avec 60 points visibles se partage.
- La taille de la scène fixe la résolution reçue : 1 point de la scène par pixel d'image,
  à l'échelle de l'écran qui la porte.
- Toute l'app est exclue de la capture, comme pour l'enregistrement : la scène, le popover
  et les réglages ouverts pendant le partage restent hors de l'image.

Décisions du lot 2 (11 décembre 2026) :
- Le filtre garde les fenêtres des apps cochées (`SCContentFilter(display:including:exceptingWindows:)`)
  et le pose par `updateContentFilter`, sans arrêter le flux. Vérifié sur macOS 27.2 : là
  où aucune app cochée n'a de fenêtre, l'image est noire, sans fond d'écran, barre des
  menus ni Dock. Une app non cochée passée devant n'apparaît pas, et une fenêtre ouverte
  après la pose du filtre par une app cochée entre dans l'image.
- Une app se retient par son `bundleIdentifier`. Multitool reste hors de l'image même coché,
  reconnu par son processus et par son `bundleIdentifier`.
- Après relecture : la liste vide ne veut plus dire « toute la zone ». Un interrupteur
  distinct choisit le mode, et le mode limité ne retombe jamais sur toute la zone : sans
  app cochée listée, l'image est noire (`including: []`, vérifié à l'image). Quitter la
  seule app cochée ou échanger 2 apps ne montre donc plus le bureau.
- Échec fermé : en mode limité, une mise à jour du filtre qui échoue arrête le partage avec
  un message, au lieu de garder un filtre qui peut montrer une app décochée.
- Une app cochée lancée pendant le partage n'est listée par ScreenCaptureKit qu'une fois
  sa première fenêtre ouverte : le filtre est relu chaque seconde, 15 secondes au plus.

Décisions du lot 3 (11 décembre 2026) :
- Une fenêtre seule se capture par `SCContentFilter(desktopIndependentWindow:)` et se
  change par `updateContentFilter` sans couper le flux, en 250 à 300 ms entre la demande
  et le filtre posé. Vérifié sur macOS 27.2.
- `scalesToFit` et `preservesAspectRatio` ajustent la fenêtre sans déformation mais la
  placent en haut à gauche de l'image : la scène et les aperçus n'en montrent que la
  partie occupée, centrée, d'après le `contentRect` de chaque image.
- Seule une fenêtre d'une app choisie entre dans le filtre. Sans fenêtre à montrer,
  l'image est noire, jamais l'écran.
- L'app de la fenêtre montrée qui quitte arrête le flux (erreur -3815) : un nouveau flux
  repart dans la même scène, sur la fenêtre la plus en avant des apps choisies ou le noir.
  Une fenêtre fermée n'arrête pas le flux : une vérification toutes les 0,5 s la remplace.
- Décision n° 1645 : le focus sur une app non choisie ne change pas l'image.

Décisions du lot 4 (12 décembre 2026) :
- La scène réduite garde sa taille : l'app de visio la capture à sa taille en pixels.
  Vérifié sur macOS 27.2 : envoyée derrière et recouverte, elle se capture seule en entier.
- Quand Multitool devient actif, ses fenêtres passent devant, la scène réduite comprise,
  environ 12 ms après `didBecomeActive`. Renvoyée derrière depuis cette notification, elle
  ne passe jamais devant (rang relevé toutes les millisecondes).
- La fenêtre témoin porte `sharingType = .none` : absente des images de ScreenCaptureKit,
  mais encore listée par `SCShareableContent`. Les filtres du partage l'écartent aussi
  d'eux-mêmes, vérifié à l'image avec la fenêtre témoin rendue capturable.
- Changement de liste pendant un partage d'apps : chaque passage de la mise à jour relit
  la liste en vigueur après ses attentes, et la fenêtre montrée doit passer le contrôle
  des apps choisies avec cette liste, sinon la fenêtre la plus en avant des apps
  restantes ou le noir. Une app retirée quitte l'image en 103 à 127 ms et n'y revient
  pas, même avec une demande concurrente dans les 100 ms. Pendant une relance du flux,
  une image noire la remplace aussitôt.

Cadrage détaillé du lot 1, mesures comprises : [docs/regionshare-lot1-brief.md](regionshare-lot1-brief.md).
Cadrage du lot 2 : [docs/regionshare-lot2-brief.md](regionshare-lot2-brief.md).
Cadrage du lot 3 : [docs/regionshare-lot3-brief.md](regionshare-lot3-brief.md).
Cadrage du lot 4 : [docs/regionshare-lot4-brief.md](regionshare-lot4-brief.md).

## 6. Anti-veille (façon Amphetamine, simplifiée)

**Besoin** : laisser tourner les sessions Claude Code sans que le Mac s'endorme ou se
verrouille, y compris quand le chargeur est débranché.

Mesuré le 26 décembre 2026 sur macOS 27.2.1 : Amphetamine active en continu depuis 19:05,
le Mac s'est endormi capot fermé plusieurs fois entre 20:48 et 00:03 (`pmset -g log`,
« Clamshell Sleep »). Les demandes d'éveil ordinaires ne retiennent que la veille par
inactivité.

Décisions du 27 décembre 2026 (Maxime, demandes Enba n° 2197 et 2198) :
- le capot fermé est couvert, avec un interrupteur séparé, éteint par défaut, parce qu'un
  Mac qui tourne fermé dans un sac chauffe ;
- sur batterie, l'anti-veille continue jusqu'à 20 %, puis rend au Mac sa veille normale et
  reprend au retour du secteur.

Découpage :
1. **Capot ouvert** (écrit le 27 décembre 2026) : interrupteur dans le popover, page de
   réglages, seuil de batterie, icône pleine dans la barre des menus.
2. **Capot fermé** : réglage système `SleepDisabled` (`pmset disablesleep`), qui demande
   root, donc posé par le helper. Il ne se lève pas seul comme les demandes du lot 1 : le
   helper devra le remettre à 0 si l'app quitte, plante ou se met à jour. À mesurer avant
   d'écrire, avec `scripts/measure-lid.sh` : tient-il capot fermé, au débranchement et au
   rebranchement, et la session se verrouille-t-elle ?
