# Brief : Partage, lot 1 (scène visible et ressources)

Branche `regionshare-lot1`, à créer depuis `main` (0.11.1, `aea0be7`). Cible : macOS 27.2,
minimum macOS 14. Accord de Maxime du 11 décembre 2026 (n° 1625).

Besoin de Maxime (10 décembre 2026) : partager dans Meet et Teams plusieurs apps choisies,
sans le reste du bureau, depuis un écran de 34 pouces trop chargé pour être partagé entier.
Ce lot rend la sortie du partage utilisable et réduit sa consommation. Le choix des apps
est le lot 2.

## 1. Ce que l'existant impose

- Le partage diffuse la zone dans une fenêtre invisible (`alphaValue = 0`, niveau des
  icônes du bureau) que l'app de visio doit lister. Sur macOS 27.2.1, Meet (Chrome), Teams
  et Zoom passent par le sélecteur de macOS, où on clique la fenêtre à partager : une
  fenêtre invisible ne peut pas être choisie.
- Essais de Maxime avec une sonde, petite app d'essai retirée du repo depuis (10 et 11
  décembre 2026) :

  | Fenêtre d'essai | Résultat |
  |---|---|
  | Invisible (`alphaValue` 0 ou 0,02), tout niveau | Impossible à choisir |
  | Visible, hors Mission Control (`.stationary`, `.ignoresCycle`) | Ne se partage pas |
  | Écran virtuel (`CGVirtualDisplay`) | Ne se partage pas |
  | Normale et visible | Se partage, y compris recouverte et sans icône au Dock |
  | Normale, garée au bord de l'écran (60 points visibles) | Se partage |

- La capture prend `content.displays.first` et l'échelle de `NSScreen.main` : avec
  plusieurs écrans, la zone capturée peut être celle d'un autre écran. Le module Captures
  fait déjà le bon choix (`CaptureEngine.swift`, écran sous le pointeur puis
  `displayID`).
- La capture tourne à 30 images par seconde, en ×2 forcé, et chaque image passe par une
  `Task` sur le fil principal puis par un `PassthroughSubject`.
- L'app de visio capture la fenêtre de sortie à sa taille en pixels : la taille de cette
  fenêtre fixe la résolution reçue par les participants.
- Pas de cible de tests dans `Package.swift` : la vérification passe par une option de
  développement du binaire, comme `--record-demo`.

## 2. Périmètre

Dans le lot :
- la sortie devient une fenêtre normale et visible, la « scène »,
- la scène se gare au bord de l'écran et se ramène devant,
- la zone se trace sur l'écran sous le pointeur, et c'est cet écran qui est capturé,
- résolution plafonnée et cadence réglable,
- mesure de la consommation avant et après.

Hors du lot : choix des apps (lot 2), cadre visible autour de la zone, déplacement de la
zone en direct, raccourci clavier, pause, son.

Abandonné : la fenêtre invisible, l'écran virtuel, la caméra virtuelle.

## 3. Conception

### 3.1 Scène (`RegionShare/ShareWindowController.swift`)

- Fenêtre titrée, fermable, `level = .normal`, `alphaValue = 1`, `collectionBehavior` par
  défaut. Titre : « Multitool — Scène ». Fermer la scène arrête le partage (déjà le cas).
- Sous-classe de `NSWindow` qui ne ramène pas la fenêtre dans l'écran
  (`constrainFrameRect` rend le rectangle reçu), pour qu'elle puisse être garée.
- Taille du contenu : la taille de l'image capturée en pixels, divisée par l'échelle de
  l'écran qui porte la scène. Une image y occupe donc 1 pixel pour 1 pixel. Non
  redimensionnable.
- 2 positions :
  - **devant** : centrée sur l'écran de la zone, au-dessus des autres fenêtres. Position
    de départ, pour que Maxime la clique dans le sélecteur.
  - **garée** : contre un bord de l'écran de la zone qu'aucun autre écran ne touche, 60
    points restant visibles. Ordre de préférence : bas, droite, gauche. Sans bord libre,
    la scène reste à sa place et passe derrière les autres fenêtres (`orderBack`).
- La scène reste exclue de la capture, comme toutes les fenêtres de Multitool.

### 3.2 Capture (`RegionShare/RegionShareController.swift`, `RegionShare/RegionSelector.swift`)

- Le sélecteur s'ouvre sur l'écran sous le pointeur. `RegionSelector` rend la zone et son
  `NSScreen`. `SCDisplay` est retrouvé par `displayID`, l'échelle est celle de cet écran.
- Taille capturée : la zone en pixels de son écran, réduite sans déformation pour tenir
  dans le plafond de résolution (`scalesToFit = true` quand elle est réduite).
- `minimumFrameInterval` suit la cadence réglée. `queueDepth` passe de 5 à 3.
- Les images arrivent sur une file série dédiée. Seule la dernière image en attente est
  posée sur le calque de la scène, par un seul passage sur le fil principal : une image
  plus récente remplace celle qui n'a pas encore été posée.
- L'aperçu des réglages et du popover ne s'abonne que tant que sa vue existe (déjà le
  cas) et reçoit les mêmes images.
- `SCStreamConfiguration` est remise à jour par `updateConfiguration` quand un réglage
  change pendant un partage. La scène reprend alors sa taille.

### 3.3 Réglages (`Core/Settings.swift`, `UI/Panes/ScreenPanes.swift`, `UI/PopoverView.swift`)

- `regionShare.fps` : 15 (défaut) ou 30.
- `regionShare.maxHeight` : 1080 (défaut), 1440, ou 0 pour la résolution de l'écran.
- Pendant un partage, un bouton « Garer la scène » ou « Montrer la scène », dans le
  volet et dans le popover.
- Note du volet réécrite : dans Meet, Teams ou Zoom, partager une fenêtre puis cliquer
  « Multitool — Scène ».

### 3.4 Option de développement (`App/AppDelegate.swift`)

`--share-demo [--share-seconds n]` : partage sans sélecteur la zone (100, 100, 640, 400)
de l'écran principal pendant n secondes (10 par défaut), au-dessus de la mire animée de
`--record-demo`. Écrit dans le journal le nombre d'images reçues et posées, le temps
processeur de Multitool (`getrusage`) et la taille de l'image, puis arrête le partage.

### 3.5 Documentation

`README.md` (ligne du module, usage), `docs/ROADMAP.md` (ligne Partage, décisions du
lot).

## 4. Fichiers et découpage

Un seul passage, 7 fichiers : `RegionShare/ShareWindowController.swift`,
`RegionShare/RegionShareController.swift`, `RegionShare/RegionSelector.swift` (appelé
aussi par `Screenshot/ScreenshotModule.swift`, signature à garder compatible),
`Core/Settings.swift`, `UI/Panes/ScreenPanes.swift`, `UI/PopoverView.swift`,
`App/AppDelegate.swift`.

Avant toute modification : mesure de référence. `--share-demo` est écrit en premier, sur
le code actuel, et sa mesure est notée en section 8.

## 5. Terminé quand

- `swift build -c release` passe sans avertissement nouveau.
- `--share-demo` tourne 10 secondes et écrit ses mesures, avant et après.
- À 15 images par seconde et 1080 au plus, le temps processeur de Multitool pendant la
  démo est inférieur à la mesure de référence. L'écart est noté en section 8, quel qu'il
  soit.
- La scène apparaît dans `CGWindowListCopyWindowInfo` avec `layer = 0` et `alpha = 1`.
- La zone tracée sur un écran secondaire donne l'image de cet écran.
- Relecture indépendante faite, corrections appliquées.

## 6. À essayer à l'écran par Maxime

1. Tracer une zone sur le 34 pouces, puis dans Meet partager une fenêtre et cliquer la
   scène : les participants voient la zone.
2. Même essai dans Teams.
3. « Garer la scène » : elle glisse au bord, le partage continue, l'image reste entière.
4. Tracer une zone sur l'écran du portable et sur l'écran du dessus : l'image est la
   bonne.
5. Passer de 15 à 30 images par seconde pendant un partage de vidéo : la différence se
   voit côté participants.
6. Changer de Space ou passer une app en plein écran : noter si le partage continue.

## 7. Mineurs notés, sans correction

- Le changement de Space et le plein écran d'une autre app n'ont pas été essayés avec la
  sonde. Si le partage s'arrête, la correction est un lot à part.
- L'icône de Multitool disparaît de la barre des menus dans l'image partagée, parce que
  toute l'app est exclue de la capture.
- Un échec de `updateConfiguration` n'est visible que dans le journal : le partage continue
  avec l'ancienne configuration.
- Le plafond ne limite que la hauteur : une bande très large n'est pas réduite. Décision de
  la session, le nombre de pixels reste de l'ordre du 1080p.
- Le tampon précédent est libéré juste après le commit du calque : une déchirure est
  possible en théorie, elle n'a pas été observée.

## 8. Mesures et décisions prises pendant la réalisation

### Mesures du 11 décembre 2026

`--share-demo`, zone (100, 100, 640, 400) de l'écran principal (34 pouces, 3440 × 1440,
échelle 1), au-dessus de la mire animée. Le processeur est celui de Multitool seul
(`getrusage`, user + system), sur les 10 secondes du partage, comparé aux 10 secondes au
repos qui le précèdent, mire animée comprise. Le travail de capture de ScreenCaptureKit et
du WindowServer n'est pas compté : il tourne hors de Multitool.

| Essai | Écran capturé | Images reçues / posées | Image | Processeur partage | Processeur repos |
|---|---|---|---|---|---|
| Avant, code tel quel | écran du dessus (display 2), pas l'écran principal | 1 / 1 en 10,2 s | 640 × 400 | 0,379 s (3,7 %) | 0,439 s (4,2 %) |
| Avant, écran forcé sur le principal (essai seulement) | principal | 290 / 290 en 10,5 s | 640 × 400 | 0,450 s (4,3 %) | 0,447 s (4,4 %) |
| Même essai, 2e passage | principal | 287 / 287 en 10,5 s | 640 × 400 | 0,433 s (4,1 %) | 0,369 s (3,7 %) |
| Après, 15 images/s, 1080 au plus | principal | 150 / 150 en 10,3 s | 640 × 400 | 0,365 s (3,6 %) | 0,440 s (4,2 %) |
| Après, 30 images/s | principal | 279 / 279 en 10,5 s | 640 × 400 | 0,429 s (4,1 %) | 0,430 s (4,3 %) |
| Après, 30 images/s, aperçu des réglages ouvert | principal | 110 / 110 en 4,0 s | 640 × 400 | 5,7 % | 4,5 % |

- Le code d'avant capturait le premier écran de ScreenCaptureKit, ici l'écran du dessus :
  la zone y était immobile, d'où 1 seule image. La mesure de référence brute ne mesure donc
  pas un partage. La 2e référence corrige seulement le choix de l'écran, le temps de l'essai.
- À 15 images par seconde, le processeur du partage est inférieur aux 3 références :
  −0,014 s contre le code tel quel, −0,07 à −0,085 s (−16 à −19 %) contre la référence
  corrigée. L'écart est du même ordre que la variation du repos d'un essai à l'autre
  (0,369 à 0,447 s) : sur cette zone, le partage coûte presque rien à Multitool, avant comme
  après. Le gain attendu de 15 images par seconde porte surtout sur ScreenCaptureKit, le
  WindowServer et l'app de visio, non mesurés ici.
- Avec l'aperçu ouvert, `queueDepth` 3 suffit : 27 images par seconde sur 30.
- Écrans secondaires (`--share-screen`) : l'écran du portable (échelle 2) donne display 1,
  une image de 1280 × 800 et une scène de 640 × 400 points, 61 images en 4,2 s à 15 images
  par seconde. L'écran du dessus donne display 2, 60 images en 4,1 s. La mire bouge sur ces
  écrans : les images reçues prouvent que c'est leur contenu qui est capturé.
- La scène, dans `CGWindowListCopyWindowInfo` : nom « Multitool — Scène », `layer` 0,
  `alpha` 1, devant, garée et ramenée. Garée en bas de l'écran principal, son haut est à
  1380 sur 1440 : 60 points visibles, 30 images posées en 2 s. Sur l'écran du dessus, dont
  le bas touche l'écran principal, elle se gare à droite.
- Changement de configuration pendant le partage (200 px, 30 images par seconde) : image
  de 320 × 200, scène redimensionnée et toujours garée, 55 à 62 images posées en 2 s.
- Hauteur maximale sur l'écran entier : 2580 × 1080 au plafond 1080 sur le 34 pouces,
  1671 × 1080 sur l'écran du portable, proportions gardées à 0,01 % près (1670 × 1080
  après les corrections ci-dessous).

### Décisions prises seul

- Mesure : `--share-demo` attend 10 s après le lancement puis mesure le repos pendant la
  même durée que le partage. Sans cela, le démarrage des autres modules (12 % d'un cœur
  pendant les premières secondes) masquait le coût du partage.
- Mesure : le résultat s'écrit au niveau `notice`, conservé par le journal de macOS. Le
  niveau `info` n'est pas relisible après coup sans `log stream`.
- Mesure : 2 références au lieu d'une, parce que le code d'avant capturait le mauvais écran.
  La 2e a été prise avec une modification temporaire, retirée ensuite.
- Le code d'avant a reçu des compteurs d'images pour la référence. Ils restent dans le code
  final, sur la nouvelle file d'images.
- `--share-demo` fait plus que le brief : options `--share-screen`, `--share-fps`,
  `--share-max-height`, puis, après la mesure, garage de la scène, changement de
  configuration et lecture de la scène dans la liste des fenêtres. Raison : vérifier les
  points de la section 5 sans essai à la main. Les options de cadence et de hauteur ne
  passent pas par `Settings` : un essai avec `-regionShare.fps` en argument de lancement a
  écrit la valeur dans les préférences réelles (le `didSet` d'une propriété `@Published`
  s'exécute dans `init`). La clé a été supprimée, elle n'existait pas avant le lot.
- Exclusion de la capture : toute l'app (`excludingApplications`), comme
  `CaptureRecorder`, au lieu de la liste des fenêtres prise au démarrage. Raison : le
  popover et les réglages ouverts pendant le partage restaient sinon dans l'image.
- `RegionSelector` n'a pas changé : le contrôleur lui passe l'écran sous le pointeur et le
  retient. La signature reste celle qu'appelle `ScreenshotModule`.
- Le calcul « zone alignée sur les pixels » est recopié une 3e fois dans le contrôleur :
  il est privé dans `CaptureEngine` et `CaptureRecorder`, hors des fichiers du lot.
- Le plafond porte sur la hauteur seule, comme le réglage. Une bande très large (3440 × 600
  sur le 34 pouces) n'est pas réduite.
- Un compteur de session écarte un démarrage repris après un arrêt (le flux restait sinon
  orphelin) et une image en attente d'un partage arrêté.
- « Choisir une zone » marche aussi après une erreur. Avant, le bouton était affiché mais ne
  faisait rien dans cet état.
- La scène reprend sa taille quand elle passe sur un écran d'une autre échelle, pour rester
  à 1 pixel pour 1 pixel. Hors garage, un redimensionnement garde son coin haut gauche.
- Le journal du partage passe par la catégorie `AppDelegate` : `Log.swift` est hors des
  fichiers du lot.
- Volet : nouvelle section « Image » avec « Images par seconde » (15, 30) et « Hauteur
  maximale » (1080 px, 1440 px, Écran), rangée « Scène » pendant un partage.
- `docs/ROADMAP.md` n'avait pas de ligne Partage : ligne 5 et section 5 ajoutées.

### Mineurs notés, sans correction

- Un réglage changé pendant le démarrage du partage (moins d'une seconde) ne s'applique
  qu'au changement suivant.
- Si l'écran de la zone est débranché pendant un partage, la scène se gare d'après l'ancien
  cadre de cet écran.

### Corrections après relecture

Relecture indépendante faite le 11 décembre 2026, corrections appliquées en une passe :

- Repli du filtre : la scène s'ouvre avant la lecture de `SCShareableContent`. Si
  Multitool manque dans la liste des apps et que la scène n'est pas encore listée, le
  contenu est relu après 0,5 s. Sans cela, le repli fenêtre par fenêtre ne connaissait pas
  la scène, qui se serait capturée elle-même.
- 1 pixel pour 1 pixel sur écran ×2 : la largeur et la hauteur de l'image sont arrondies au
  multiple inférieur de l'échelle de l'écran de la zone. La zone capturée perd le pixel en
  trop à droite et en bas au lieu d'être étirée. L'écran entier du portable au plafond 1080
  donne 1670 × 1080 au lieu de 1671 × 1080, donc une scène de 835 points sans
  rééchantillonnage. Limite : une scène déplacée à la main d'un écran ×1 vers un écran ×2
  peut retomber sur une demi-largeur.
- Arrêt depuis l'indicateur de partage de macOS (`SCStreamError.userStopped`) : retour à
  « Aucun partage », plus d'erreur affichée. Non essayé, l'indicateur ne se pilote pas par
  la démo.
- Réglage changé pendant le démarrage : une fois le partage lancé, la configuration
  appliquée est comparée aux réglages et remise à jour si elles diffèrent. `--share-demo`
  n'est pas concerné, ses options remplacent les réglages.
- `WindowMover.swift` : le redimensionnement au geste laisse passer une fenêtre de
  Multitool sans `.resizable`, pour que la scène garde la taille de son image. Les autres
  fenêtres de l'app touchées par le geste (réglages, moniteur, captures, presse-papiers)
  sont redimensionnables et ne changent pas. Le cadre d'enregistrement et la bande de la
  barre des menus sont au niveau `.statusBar`, hors de portée du geste.
- `captureResolution` : laissée par défaut. Essai sur l'écran ×2 du portable avec une sonde
  temporaire, retirée depuis : l'image arrive en 1280 × 800 comme demandé, et le bord net
  du carré de la mire tombe sur la ligne 320 sans ligne mélangée. Les paires de pixels
  voisines se séparent sur les bords du carré (46 par image) aussi bien par défaut qu'avec
  `.nominal` : ScreenCaptureKit livre l'image native dès que la taille demandée est en
  pixels de l'écran. Aucun écart constaté, donc pas de `.best`.
- Mesures après corrections, 15 images/s, 1080 au plus : écran principal, 153 images
  reçues et posées en 10,5 s, 0,343 s de processeur contre 0,455 s au repos. Écran du
  portable, 1280 × 800, 155 images en 10,6 s, 0,378 s contre 0,464 s au repos.
