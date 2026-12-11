# Brief : Partage, lot 2 (choix des apps)

Branche `regionshare-lot2`, à créer depuis `main` (0.12.0, `28d1372`). Cible : macOS 27.2,
minimum macOS 14. Statut : proposé le 11 décembre 2026, en attente de l'accord de Maxime.

Besoin de Maxime (10 décembre 2026) : partager plusieurs apps choisies à la fois, sans le
reste du bureau. Décision n° 1624 du 11 décembre : la scène montre une zone tracée, réduite
aux apps cochées, à leur place réelle. Le lot 1 (`docs/regionshare-lot1-brief.md`) a posé
la scène, que Maxime confirme partageable le 11 décembre sur la 0.12.0.

## 1. Ce que l'existant impose

- Le partage capture un écran moins Multitool
  (`SCContentFilter(display:excludingApplications:exceptingWindows:)`,
  `RegionShareController.filter`), recadré par `sourceRect` sur la zone.
- ScreenCaptureKit sait faire l'inverse par une API publique :
  `SCContentFilter(display:including:exceptingWindows:)` ne garde que les fenêtres d'une
  liste d'apps. `SCStream.updateContentFilter` change le filtre sans arrêter le flux.
- Une app se reconnaît d'un lancement à l'autre par son `bundleIdentifier`.
- Non vérifié sur macOS 27 : ce que ce filtre montre là où aucune app cochée n'a de
  fenêtre (attendu : du noir, sans fond d'écran ni barre des menus), et le sort des menus
  déroulants et des fenêtres de dialogue des apps cochées.

## 2. Périmètre

Dans le lot :
- cocher les apps à montrer, parmi celles qui ont une fenêtre,
- la liste est retenue d'un partage à l'autre,
- cocher ou décocher pendant un partage change l'image sans le couper,
- une app cochée lancée pendant un partage entre dans l'image,
- un interrupteur « Limiter aux apps cochées », éteint par défaut. Éteint, le partage
  montre toute la zone, comme en 0.12.0, quelle que soit la liste. Allumé, l'image ne
  contient que les fenêtres des apps cochées, et elle est noire si aucune n'en a : jamais
  de repli sur toute la zone dans ce mode (décision de la session du 11 décembre, après
  relecture, à la place de « sans app cochée, le partage montre tout »).

Hors du lot : choisir une fenêtre plutôt qu'une app, suivre la fenêtre active, cadre
visible autour de la zone, raccourci, pause, plusieurs listes nommées.

## 3. Conception

### 3.1 Réglage (`Core/Settings.swift`)

- `regionShare.appsOnly` : l'interrupteur « Limiter aux apps cochées », faux par défaut.
- `regionShare.apps` : la liste des `bundleIdentifier` cochés, vide par défaut, retenue
  même interrupteur éteint. Au chargement, les chaînes vides et les doublons sont retirés,
  et une valeur rejetée s'écrit dans le journal.

### 3.2 Filtre (`RegionShare/RegionShareController.swift`)

- `filter(content:display:keeping:choice:)` reçoit l'interrupteur et la liste.
  Interrupteur éteint : filtre de la 0.12.0. Allumé :
  `SCContentFilter(display:including:exceptingWindows:)` avec les `SCRunningApplication`
  dont le `bundleIdentifier` est coché, Multitool exclu (par processus et par
  `bundleIdentifier`) même s'il est coché par erreur. Aucune app listée : `including: []`,
  image noire.
- Le filtre est recalculé, puis posé par `updateContentFilter`, quand la liste change et
  quand une app se lance ou se ferme (`NSWorkspace.didLaunchApplicationNotification`,
  `didTerminateApplicationNotification`). Les recalculs rapprochés sont regroupés, comme
  `scheduleReconfiguration`.
- Échec d'une mise à jour (`SCShareableContent`, écran introuvable, `updateContentFilter`) :
  interrupteur allumé, le partage s'arrête et passe en erreur avec un message en
  français. Éteint, l'ancien filtre reste et l'échec s'écrit dans le journal.
- Un filtre identique au précédent n'est pas reposé.
- Le contrôleur publie le résumé du filtre réellement posé : toute la zone, N apps
  réellement dans le filtre, ou rien à montrer.

### 3.3 Interface (`UI/Panes/ScreenPanes.swift`, `UI/PopoverView.swift`)

- Volet : section « Apps partagées », une rangée par app qui a une fenêtre (icône, nom,
  interrupteur), triée par nom. Une app cochée qui ne tourne pas reste listée, grisée,
  pour pouvoir la décocher. En tête, l'interrupteur « Limiter aux apps cochées » : éteint,
  la liste est grisée et ses interrupteurs inactifs. Pendant un partage, une rangée
  « Dans l'image » donne le résumé du filtre posé.
- Popover : sous la rangée du partage, le résumé du filtre posé pendant un partage
  (« Dans l'image : 2 apps »), sinon le choix enregistré, et un bouton qui ouvre le volet.
- La liste des apps se rafraîchit à l'ouverture du volet et aux notifications de
  lancement et de fermeture, pas en continu.

### 3.4 Option de développement (`App/AppDelegate.swift`)

`--share-demo --share-apps <bundle id,...>` : partage la zone de démo limitée à ces apps,
enregistre 1 image de la scène dans un fichier, puis éteint l'interrupteur, le rallume, et
le laisse allumé sans app, une image à chaque étape. Les changements passent par le même
observateur, le même regroupement et la même mise à jour que le volet, sans écrire les
réglages.

### 3.5 Documentation

`README.md` et `docs/ROADMAP.md`, section Partage.

## 4. Fichiers et découpage

Un seul passage, 5 fichiers de code. Ordre imposé : `--share-apps` et le filtre d'abord,
avec les 2 images lues par la session. Si le filtre ne se comporte pas comme attendu
(fond d'écran visible, menus absents), arrêt et retour à Maxime avant l'interface.

## 5. Terminé quand

- `swift build -c release` passe sans avertissement nouveau.
- Les 2 images de `--share-apps` montrent : les apps cochées seules sur fond uni, puis
  toute la zone.
- Cocher et décocher pendant la démo ne coupe pas le flux (le compteur d'images continue).
- Relecture indépendante faite sur le filtre et son cycle de vie, corrections appliquées.

## 6. À essayer à l'écran par Maxime

1. Allumer « Limiter aux apps cochées », cocher 2 apps, tracer une zone qui couvre leurs
   fenêtres, partager dans Meet : seules ces 2 apps sont visibles, le reste est noir.
2. Passer une 3e app non cochée devant : elle n'apparaît pas chez les participants.
3. Ouvrir un menu et une fenêtre de dialogue d'une app cochée : noter s'ils sont visibles.
4. Échanger 2 apps pendant le partage (décocher A, cocher B) : le bureau n'apparaît à
   aucun moment, le partage continue.
5. Quitter la seule app cochée : l'image devient noire, le popover dit « Aucune app à
   montrer : image noire ». La relancer : elle revient.
6. Éteindre l'interrupteur pendant le partage : toute la zone apparaît, la liste reste.
7. Cocher Google Meet installé comme app depuis Chrome, Chrome décoché : noter si sa
   fenêtre apparaît.

## 7. Mineurs notés, sans correction

- Corrigé après relecture : quitter la seule app cochée faisait montrer toute la zone.
- Le pointeur reste dans l'image, y compris au-dessus des parties noires
  (`showsCursor`, inchangé depuis le lot 1).
- Les menus déroulants et les fenêtres de dialogue des apps cochées n'ont pas été essayés :
  la démo n'ouvre rien dans les apps de l'utilisateur. Point 3 de la section 6.
- Le lancement d'une app cochée pendant un partage n'a pas été essayé, pour la même raison.
  Point 5 de la section 6.
- Web apps de Chrome : ScreenCaptureKit liste Google Meet installé comme app sous son
  propre identifiant (`com.google.Chrome.app.…`, 14 fenêtres), pas comme Chrome. Le volet
  le dit, mais l'image d'une web app cochée seule n'a pas été vue. Point 7 de la section 6.
- La liste des fenêtres (`CGWindowListCopyWindowInfo`) est lue sur le fil principal à
  l'ouverture du volet et à chaque lancement ou fermeture d'app pendant qu'il est ouvert.
- Les parties sans fenêtre arrivent transparentes (alpha 0), pas noires : la scène les
  montre en noir par la couleur de fond de son calque. Ce que reçoivent Meet et Teams
  passe par la scène, donc en noir, non vérifié chez un participant (point 1).
- La liste du volet ne suit pas une fenêtre ouverte ou fermée sans lancement ni fermeture
  d'app : elle se relit à la réouverture du volet.
- Le popover n'a pas été vérifié à l'écran, seulement construit.
- Pas de délai maximal sur `SCShareableContent` ni sur `updateContentFilter` : si
  ScreenCaptureKit ne répond jamais, l'ancien filtre reste posé.
- Cocher Finder fait sans doute apparaître les icônes du bureau, qui sont des fenêtres du
  Finder. Non vérifié.

## 8. Mesures et décisions prises pendant la réalisation

### Essais du 11 décembre 2026

`--share-demo --share-apps com.tinyspeck.slackmacgap,org.mozilla.firefox --share-region
0,0,1800,1100`, écran principal (34 pouces, échelle 1), image de 1767 × 1080 px à
15 images par seconde. Chrome, Jean-Claude et Aperçu, non cochés, étaient devant Slack et
Firefox dans la zone.

| Image | Ce qu'elle montre |
|---|---|
| `apps.png`, Slack et Firefox cochés | Slack et Firefox entiers, y compris leurs parties cachées à l'écran par Chrome et Jean-Claude. Noir partout ailleurs : pas de fond d'écran, pas de barre des menus, pas de Dock. La mire de la démo est gardée. |
| `nouvelle-fenetre.png`, 2e mire ouverte après la pose du filtre | La 2e mire apparaît : le filtre par app suit les fenêtres qu'une app incluse ouvre ensuite. |
| `tout.png`, tout décoché pendant le partage | Toute la zone : barre des menus, Dock, fond d'écran, Chrome devant. |

- Flux pendant le changement de filtre : état `sharing` du début à la fin, 2 images reçues
  pendant la mise à jour (0,65 s), 28 dans les 2 s suivantes. Le flux n'est pas coupé.
- Liste vide : `--share-demo` du lot 1 rejoué, filtre « whole region », 15 images en
  1,06 s, scène garée puis reconfigurée comme au lot 1.
- `defaults read com.mmengual.multitool` ne contient pas `regionShare.apps` après les essais.

### Décisions prises seul

- Démo : `--share-apps` ne mesure pas le processeur et ne fait pas l'attente de 10 s du
  lot 1, pour que l'essai dure 6 s. Options ajoutées : `--share-region x,y,w,h` (zone en
  points, pour que l'image contienne des fenêtres réelles) et `--share-images <dossier>`.
  Une 3e image, `nouvelle-fenetre.png`, vérifie qu'une fenêtre ouverte après la pose du
  filtre entre dans l'image : c'est la condition pour que les apps lancées pendant le
  partage et leurs dialogues apparaissent.
- Démo avec apps cochées : la mire est une fenêtre de Multitool. Le filtre inclut alors
  Multitool et excepte toutes ses autres fenêtres, scène comprise. Hors démo, Multitool
  n'est jamais inclus.
- App cochée lancée pendant le partage : ScreenCaptureKit ne la liste qu'avec une fenêtre.
  Tant qu'elle manque à la liste, le filtre est relu chaque seconde, 15 s au plus. Sans
  cela, une app lancée sans fenêtre immédiate ne serait jamais entrée dans l'image.
- Une app qui se ferme peut rester listée un instant par ScreenCaptureKit : le filtre ne
  retient que les apps encore présentes dans `NSWorkspace.runningApplications`.
- Regroupement des recalculs : 1 mise à jour en attente au plus, lancée 0,3 s après la
  première demande et après la mise à jour en cours. Une demande faite pendant le démarrage
  du partage est rejouée une fois le partage lancé.
- Volet : une app compte si elle a une fenêtre de niveau normal d'au moins 40 × 40 points.
  Une app du Dock compte même fenêtre réduite ou sur un autre bureau. Une app de la barre
  des menus ne compte qu'avec une fenêtre à l'écran : sans cette règle, des agents de VPN
  (FortiClient, GlobalProtect) apparaissaient par leurs fenêtres cachées. Une app cochée
  qui tourne sans fenêtre reste listée, non grisée.
- Volet : la liste se relit aussi 2 s après un lancement, le temps que l'app ouvre sa
  première fenêtre.
- Popover : le bouton s'appelle « Choisir les apps » et ouvre la page du module.
- Le résumé de chaque filtre posé (apps retenues) s'écrit au niveau `info` du journal.

### Corrections après relecture

Relecture indépendante faite le 11 décembre 2026. Défaut bloquant : la liste vide, ou une
app cochée quittée ou en cours de relance, faisait montrer toute la zone, donc le bureau.
Décision de la session : un interrupteur distinct, et le noir à la place du repli.

- Interrupteur `regionShare.appsOnly`. Allumé, le filtre ne garde que les apps cochées
  listées par ScreenCaptureKit, `including: []` quand il n'y en a aucune. Éteint, filtre de
  la 0.12.0 quelle que soit la liste.
- Échec fermé : interrupteur allumé, une mise à jour qui échoue arrête le partage et
  affiche « Partage arrêté : l'image n'a pas pu être limitée aux apps cochées (cause) ».
  Une mise à jour abandonnée parce que le partage s'est arrêté s'écrit dans le journal.
- Le contrôleur publie le résumé du filtre posé, que montrent le volet et le popover
  pendant un partage. Il compte les apps réellement dans le filtre.
- Réglage nettoyé au chargement : chaînes vides et doublons retirés, rejet journalisé.
- Multitool exclu aussi par `Bundle.main.bundleIdentifier`.
- Un filtre identique au précédent n'est pas reposé, y compris pendant la relecture qui
  suit le lancement d'une app.
- La démo passe par le chemin du volet : le contrôleur observe une source de choix,
  les réglages en temps normal, un `CurrentValueSubject` pendant la démo. Les réglages ne
  sont pas écrits.

Essai après corrections, mêmes apps et même zone qu'au premier essai, 15 images par
seconde :

| Image | Étape | Ce qu'elle montre |
|---|---|---|
| `apps.png` | interrupteur allumé, Slack et Firefox | Slack et Firefox seuls, noir ailleurs, mire gardée. |
| `tout.png` | 2 changements à la suite (Slack seul, puis interrupteur éteint) | Toute la zone : barre des menus, Dock, fond d'écran, Chrome. 1 seule mise à jour pour les 2 changements, 1 filtre posé. |
| `retour.png` | interrupteur rallumé | Slack et Firefox seuls de nouveau, noir ailleurs. |
| `noir.png` | allumé, aucune app cochée | Noir partout sauf la mire. |
| `noir-sans-mire.png` | même chose, mire retirée du filtre | Entièrement noir : le filtre `including: []` d'un vrai partage sans app à montrer. |

- Chaque étape : état `sharing`, 7 à 9 images reçues pendant la mise à jour, 22 à 26 dans
  les 1,5 s suivantes. Le flux continue aussi avec l'image noire.
- Les pixels sans fenêtre valent 0 avec un alpha 0. Les PNG de la démo sont posés sur du
  noir, comme la scène le fait par son calque.
- `--share-demo` sans option d'apps : « whole region », garage et reconfiguration comme
  avant.
- `defaults read com.mmengual.multitool` ne contient ni `regionShare.apps` ni
  `regionShare.appsOnly`.

Décisions prises seul pendant les corrections :
- La démo écrit une 5e image, `noir-sans-mire.png` : `noir.png` garde la mire, donc
  Multitool dans le filtre, et ne prouvait pas le cas réel `including: []`.
- Note du volet sur les web apps de Chrome : elle dit qu'une web app a sa propre ligne,
  distincte de Chrome, parce que ScreenCaptureKit et la liste des fenêtres l'attribuent à
  son propre identifiant. La consigne disait « vue comme Chrome ».
- Popover hors partage : « Toute la zone », « Limité à N apps cochées », ou « Limité,
  aucune app cochée : image noire ».

### Dernière passe, après la 2e relecture (confidentialité, sans bloquant)

- Une restriction (interrupteur allumé, ou app décochée interrupteur allumé) est posée
  sans le délai de regroupement de 0,3 s, y compris si une mise à jour regroupée attend
  déjà. Allumé pendant le démarrage, le filtre restreint est posé dès le flux lancé. Les
  changements qui élargissent restent regroupés.
- Une valeur de `regionShare.appsOnly` qui n'est pas un booléen est rejetée et journalisée.
- Après un échec en mode limité, l'erreur n'est affichée que si le partage est encore
  arrêté et que la session n'a pas changé : un partage relancé entre-temps garde son état.
- Le filtre est relu à l'activation d'une app cochée absente du filtre posé, pendant un
  partage limité : app cochée qui ouvre sa première fenêtre, ou lancée avant d'allumer
  l'interrupteur. Non essayé à l'écran.
- Le résumé compte les `bundleIdentifier` distincts, pas les processus.

Mesure du 11 décembre 2026, même démo : temps entre la demande et le filtre posé, lecture
de `SCShareableContent` comprise.

| Changement | Type | Délai |
|---|---|---|
| Interrupteur rallumé, Slack et Firefox | restriction | 195 ms |
| Allumé, liste vidée | restriction | 161 ms |
| 2 changements qui élargissent à la suite | regroupé, 1 seule mise à jour | 525 ms (fin de la mise à jour, mesurée à 100 ms près) |
| Mire retirée du filtre | regroupé | 529 ms |

Les 5 images restent conformes : apps cochées seules, toute la zone, retour aux apps
cochées, noir hors mire, noir complet. Préférences réelles sans `regionShare.apps` ni
`regionShare.appsOnly`, aucun processus de démo restant.
