# Brief : Partage, lot 4 (apps changées en direct, fenêtre témoin)

Branche `regionshare-lot4`, créée depuis `main` (0.14.1, `7d796f7`). Cible : macOS 27.2,
minimum macOS 14. Périmètre choisi par Maxime le 12 décembre 2026 (n° 1682). Accord sur ce
brief : à recevoir.

Retours de Maxime du 12 décembre 2026, après usage de la 0.14.1 en partage d'apps :
- pendant un partage, rien ne permet de changer les apps montrées, il faut arrêter et
  repartager,
- la scène prend de la place à l'écran. Il demande une fenêtre toute petite, façon
  picture in picture, le garage restant disponible.

## 1. Ce que l'existant impose

- L'app de visio capture la scène à sa taille en pixels (lot 1). Une scène réduite donnerait
  une image réduite aux participants : la scène garde donc sa taille.
- Une scène recouverte par d'autres fenêtres se partage toujours (sonde du lot 1). Non
  confirmé par Maxime en visio réelle.
- Le lot 3 a figé les apps pendant un partage. Le suivi (`FocusTracker`) et le contrôle
  unique `isShareable` reçoivent la liste des apps au démarrage.
- Garantie du lot 3, section 3.4 : seule une fenêtre d'une app choisie entre dans l'image,
  noir sinon. Elle doit tenir pendant et après un changement de liste.
- Le partage d'une zone exclut déjà les fenêtres de Multitool de son image.
- Non vérifié sur macOS 27 : ce que devient une scène envoyée derrière quand Multitool
  redevient l'app active (popover, pop-up, réglages), et une scène laissée sur un autre
  bureau.

## 2. Périmètre

Dans le lot :
- un bouton « Apps » pendant un partage d'apps, qui rouvre le pop-up et applique le choix
  sans arrêter le partage,
- un 3e état de la scène, « réduite » : la scène passe derrière les autres fenêtres et une
  petite fenêtre témoin flottante montre ce que voient les participants,
- les 2 modes de partage (zone et apps) ont la fenêtre témoin.

Hors du lot : scène réellement plus petite, bascule automatique après le choix de la scène
dans la visio (Multitool ne sait pas quand elle est choisie), raccourci, pause, cadre, son,
image qui ne se rafraîchit plus (signalée 1 fois, non reproduite).

Le garage au bord de l'écran ne change pas.

## 3. Conception

### 3.1 Apps changées en direct (`RegionShare/RegionShareController.swift`, `AppPicker.swift`, `FocusTracker.swift`)

Pop-up :
- `AppPicker.show(mode:)` avec 2 modes : `.start` (lot 3) et `.edit(current: Set<String>)`.
  Un pop-up ouvert dans l'autre mode est remplacé.
- En `.edit`, les tuiles des apps en cours sont précochées et le bouton s'appelle
  « Appliquer », inactif sans app cochée. Une app choisie qui tourne sans fenêtre garde sa
  tuile, construite depuis `NSRunningApplication`. Une app choisie qui ne tourne plus n'a
  pas de tuile et sort de la liste à « Appliquer ».
- « Appliquer » appelle `updateFocusApps`, jamais `startFocusShare`.
- Le pop-up se ferme quand le partage s'arrête, et un pop-up `.start` resté ouvert se ferme
  quand un partage démarre (mineur du lot 3).

Contrôleur :
- `updateFocusApps(_ apps: Set<String>)` : refusé hors de l'état `.sharing` d'un partage
  d'apps et pour une liste vide. Il remplace la liste dans `source`, dans le suivi et dans
  le réglage `regionShare.focusApps`, puis met toujours en file un contrôle de l'image,
  sans décider lui-même si l'app retirée est montrée.
- `requestFocus(_ target: FocusTarget, immediate: Bool = false)` : `immediate` saute les
  100 ms de regroupement. Le contrôle qui suit un changement de liste est immédiat et
  passe après la mise à jour en cours.
- Invariant de chaque passage de `updateFocus`, quelle que soit la demande : la fenêtre
  montrée doit passer `isShareable` avec la liste en vigueur. Sinon la demande devient
  « fenêtre la plus en avant des apps choisies », sinon noir. Les 2 chemins qui gardent
  l'image (fenêtre refusée, app sans fenêtre) passent par cet invariant.
- La liste n'est plus captée par valeur : `startFocusStreaming` et `restartFocusStream`
  relisent `source` après chaque attente avant de choisir ou de poser une fenêtre.
- Échec d'une mise à jour : la règle du lot 3 (garder la fenêtre précédente) ne vaut que si
  cette fenêtre passe encore `isShareable` avec la liste en vigueur. Sinon noir, et si le
  noir échoue, arrêt du partage avec son message. Une app retirée ne reste jamais à l'image
  après un échec.

Suivi :
- `FocusTracker.update(apps:)` : la liste devient modifiable. L'observateur Accessibilité
  d'une app retirée encore active est retiré. Une app ajoutée déjà active est observée tout
  de suite et sa fenêtre est demandée.

### 3.2 Scène réduite et fenêtre témoin (`RegionShare/ShareWindowController.swift`, `RegionShare/WitnessWindow.swift`, nouveau)

- La scène a 3 états, publiés par le contrôleur dans `scenePlace` à la place de
  `sceneParked` : `front` (devant), `parked` (garée, lot 1), `tucked` (réduite). Les 7
  chemins qui lisent ou remettent `sceneParked` sont repris.
- Transitions :
  - `tuckScene()` : la scène garde sa taille et sa place, passe derrière les autres
    fenêtres (`orderBack`), la fenêtre témoin s'ouvre,
  - `showScene()` depuis l'état réduit : la scène revient devant à sa place, sans être
    recentrée, la fenêtre témoin se ferme. Depuis l'état garé, comportement du lot 1,
  - `parkScene()` depuis l'état réduit : la scène repasse devant puis se gare, la fenêtre
    témoin se ferme,
  - changement de taille de l'image en état réduit : la scène garde sa place et reste
    derrière, la fenêtre témoin prend la nouvelle proportion.
- La scène réduite est renvoyée derrière quand Multitool redevient l'app active.
- Fenêtre témoin :
  - elle appartient à `ShareWindowController`, qui la ferme dans `close()` : arrêt, erreur
    et fermeture de la scène sont ainsi couverts,
  - `NSPanel` sans titre, `.nonactivatingPanel`, niveau flottant, présent sur tous les
    bureaux. Un clic dessus n'active pas Multitool, pour ne pas toucher au suivi du focus,
  - elle reçoit les mêmes images que la scène, par `display`, centrées de la même façon,
  - 320 points de large. Hauteur d'après la proportion de l'image, bornée entre 90 et 240
    points, image ajustée sur fond noir au-delà,
  - elle se déplace à la souris. Sa place est gardée d'un partage à l'autre
    (`regionShare.witnessOrigin`), par défaut le coin bas droit de l'écran de la scène. Une
    place hors de tout écran branché revient au défaut,
  - un clic sans glisser appelle `showScene()`,
  - elle n'entre jamais dans l'image partagée. Le code le garantit en partage d'apps et
    dans les 2 filtres normaux du partage de zone, qui excluent Multitool comme app. Le
    filtre de secours, posé quand ScreenCaptureKit ne liste pas Multitool, fige la liste
    des fenêtres : ouvrir la fenêtre témoin redemande alors le filtre.
- À établir par l'essai en premier : `sharingType = .none` sur la fenêtre témoin la
  retire-t-il du sélecteur de fenêtres de la visio et des captures de Multitool sur
  macOS 27 ? Si oui, il est posé. Sinon, la fenêtre témoin reste visible dans ce sélecteur
  et dans les captures, noté en mineur.

### 3.3 Interface (`UI/Panes/ScreenPanes.swift`, `UI/PopoverView.swift`)

- Popover, pendant un partage : les boutons passent sur une 2e ligne, comme les 2 boutons
  de départ. « Apps » en partage d'apps, « Réduire » ou « Montrer la scène », « Arrêter ».
- Volet : les mêmes boutons, plus « Garer la scène ». Une note dit que la scène réduite
  reste partagée derrière les fenêtres et que la fenêtre témoin montre ce que voient les
  participants.

### 3.4 Option de développement (`App/AppDelegate.swift`)

`--share-demo --share-focus <bundle id,...>` gagne 2 étapes, lancées avec
`CFFIXED_USER_HOME` vers un dossier temporaire :
- retirer de la liste l'app de la fenêtre montrée, par `updateFocusApps` : image avant et
  après, délai, état du flux, puis demande d'une fenêtre de l'app retirée, qui doit être
  refusée,
- réduire la scène : image de la scène capturée seule alors qu'une autre fenêtre la
  recouvre, image de la fenêtre témoin, rang de la scène dans la liste des fenêtres avant
  et après une activation de Multitool.

`--share-demo` seul gagne l'étape de la scène réduite, avec la vérification que la fenêtre
témoin posée dans la zone partagée n'est pas dans l'image.

### 3.5 Documentation

`README.md`, `docs/ROADMAP.md` section Partage.

## 4. Fichiers et découpage

Un passage, 1 fichier nouveau et 8 modifiés, `Core/Settings.swift` compris. Ordre imposé : la scène réduite et sa démo
d'abord. Si la scène recouverte ne se capture plus, ou si elle revient devant à chaque
activation de Multitool sans remède simple, arrêt et retour à Maxime avant la suite.

Plan relu avant réalisation le 12 décembre 2026 : la section 3.1 porte les 4 manques
relevés sur la garantie pendant un changement de liste.

## 5. Terminé quand

- `swift build -c release` passe sans avertissement nouveau.
- Scène réduite : l'image de la scène recouverte est complète, la fenêtre témoin montre la
  même image, et elle est absente de l'image partagée dans les 2 modes.
- Apps changées : l'app retirée quitte l'image sans coupure du flux, délai noté, et une
  fenêtre de cette app est refusée ensuite.
- `--share-demo` sans option, `--share-apps`, `--share-focus` et `--capture-share-test`
  donnent les mêmes résultats qu'en 0.14.1.
- Relecture indépendante faite sur la garantie pendant un changement de liste (invariant,
  liste relue après chaque attente, échec fermé) et sur le cycle de vie de la fenêtre
  témoin, corrections appliquées. La concurrence entre un changement de liste et une mise
  à jour en cours ne se démontre pas par la démo : seule cette relecture la couvre.

## 6. À essayer à l'écran par Maxime

1. Partage d'apps lancé, scène choisie dans Meet, « Réduire » : l'image continue chez les
   participants, la fenêtre témoin la montre.
2. Travailler 10 minutes scène réduite, en ouvrant le popover et les réglages de
   Multitool, puis en cliquant son icône du Dock : noter si la scène revient devant.
3. Changer de bureau scène réduite : noter si l'image continue.
4. « Apps », retirer l'app montrée, « Appliquer » : l'image passe à une autre app ou au
   noir.
5. « Apps », ajouter une app, « Appliquer », lui donner le focus : l'image suit.
6. Déplacer la fenêtre témoin, arrêter, repartager : elle revient à la même place.
7. Cliquer la fenêtre témoin : la scène revient devant.
8. Dans Meet, ouvrir le choix de fenêtre : noter si la fenêtre témoin y figure.

## 7. Mineurs notés, sans correction

- `sharingType = .none` retire la fenêtre témoin des images de ScreenCaptureKit (capture
  d'écran, capture de Multitool, partage d'écran entier d'une visio) mais pas de
  `SCShareableContent` : elle y reste listée, donc probablement dans le choix de fenêtre
  d'une visio. Choisie, elle donnerait une image vide. À regarder par l'essai 8.
- Le renvoi derrière ne suit que l'activation de Multitool. Non vérifiés : un clic sur
  l'icône du Dock quand Multitool est déjà actif, un clic sur une partie visible de la
  scène réduite. La scène garée sans bord libre (déjà derrière, lot 1) n'est pas renvoyée
  derrière à l'activation.
- Démo `--share-focus` : la fenêtre montrée fermée est remplacée en 833 à 965 ms, contre
  562 à 839 ms au lot 3. Même chemin (vérification toutes les 0,5 s), non touché par ce lot.
- Une mise à jour déjà en train de poser une fenêtre de l'app retirée (`updateContentFilter`
  en cours au moment de « Appliquer ») la pose, puis le contrôle qui suit la retire. Cette
  fenêtre peut donc rester à l'image le temps d'une mise à jour (de l'ordre de 100 ms)
  après le retrait. Le cas n'a pas été produit par la démo : la demande en cours, à 140 ms,
  lisait encore le contenu et a été refusée avec la nouvelle liste.
- Démo `--share-apps` : `noir-sans-mire.png` manquait à 1 passage, aucune image n'étant
  arrivée dans les 1,5 s du filtre noir. Cause : l'environnement, pas le lot. Rejouée
  2 fois sur la 0.14.1 construite à part et 2 fois sur le lot 4, la démo l'écrit les
  4 fois, entièrement noir, avec 23 à 25 images reçues après le filtre.
- Le reste d'une fenêtre d'app retirée déjà en cours de pose est borné par la fin de la
  mise à jour en cours plus un passage, soit jusqu'à environ 150 ms, sans délai maximal
  imposé dans le code.
- Après le 6e essai du filtre de secours (3 s), seul `sharingType = .none` écarte la
  fenêtre témoin de l'image, jusqu'à la mise à jour suivante.
- En zone limitée aux apps cochées, chaque lecture du filtre ajoutée par la réduction peut
  arrêter le partage si elle échoue (règle du lot 2, déclenchée plus souvent).
- L'observateur `didBecomeActive` de la scène n'est jamais retiré, inerte hors de l'état
  réduit.
- Le pop-up « Apps » active Multitool, comme le pop-up de départ : la scène réduite est
  alors renvoyée derrière, et l'app active précédente reprend la main à la fermeture.

## 8. Mesures et décisions prises pendant la réalisation

### Étape 1 du 12 décembre 2026 : scène réduite et fenêtre témoin

Écran principal Retina (2056 × 1329 points, échelle 2). Sonde hors dépôt d'abord, puis
démos `--share-demo` et `--share-demo --share-focus` (Slack, Firefox, 2 apps d'essai).

- Scène recouverte, capturée seule comme le fait une visio : complète dans les 2 modes.
  Zone : 1280 × 800 px, la mire entière. Apps : 1920 × 1080 px, Slack centré
  (1374 × 1079 px). 14 à 16 images reçues par seconde pendant qu'elle est recouverte.
- Fenêtre témoin : même image, même centrage (Slack 458 × 360 px dans 640 × 360, même
  proportion à 0,1 % près). 320 × 200 points en zone 16:10, 320 × 180 en apps 16:9.
- Activation de Multitool, scène réduite : sans remède, la scène passe au rang 0 environ
  12 ms après `didBecomeActive`. Renvoyée derrière depuis `didBecomeActive`, elle ne bouge
  pas : rang relevé toutes les millisecondes, 29 sur 30 avant, pendant et après (zone),
  30 sur 31 (apps). Depuis `willBecomeActive`, elle passe quand même devant.
- `sharingType = .none` : la fenêtre témoin posée sur une fenêtre de la démo est absente
  d'une capture d'écran sans exclusion (`ecran-sous-temoin.png`, couleur de la fenêtre
  dessous seulement). Elle reste listée par `SCShareableContent` (section 7).
- Partage de zone, fenêtre témoin posée sur la zone et devant la mire : absente de l'image
  partagée, et encore absente une fois rendue capturable (`.readOnly`) : le filtre seul
  l'écarte.
- Transitions, lues au journal : réduire depuis devant, montrer depuis réduit (scène
  devant à la même place, témoin fermé), garer depuis réduit (rang 0 puis au bord, témoin
  fermé), réduire depuis garé, changement de taille réduit (320 × 200 vers 1280 × 800 px,
  coin haut gauche gardé, scène toujours derrière), erreur du flux et arrêt (témoin et
  scène fermés, place `front`).
- Place de la fenêtre témoin : par défaut 1716,20 (coin bas droit, marge de 20 points).
  Une place gardée à 300,300 est reprise, une place à -50000,0 revient au défaut.
- `--share-demo` seul : « whole region », 147 images en 10,13 s, scène garée puis
  reconfigurée en 320 × 200, comme au lot 3. `--share-focus` : changements en 205 à 222 ms,
  même flux, fenêtre hors liste refusée, relances après départ d'app en 154 à 156 ms, état
  `sharing` tout du long, 0 suivi et 0 observateur Accessibilité à l'arrêt.

Décisions prises seul :
- Réduire depuis l'état garé ramène d'abord la scène au centre : l'état réduit veut
  toujours dire « à sa place, derrière ».
- Volet : chaque bouton mène à un autre état. Devant : « Réduire » et « Garer la scène ».
  Réduite : « Montrer la scène » et « Garer la scène ». Garée : « Montrer la scène » et
  « Réduire ».
- Fenêtre témoin sans bord, fond noir, ombre. Un glisser commence à 3 points, la place est
  enregistrée à la fin du glisser. Une place est hors écran quand son centre n'est sur
  aucun écran branché.
- Filtre qui liste les fenêtres de Multitool (secours, et mire de la démo) : relu toutes
  les 0,5 s, 6 fois au plus, tant que ScreenCaptureKit ne liste pas la fenêtre témoin.
- Démo : la fenêtre qui recouvre la scène est une fenêtre de la démo. La fenêtre témoin
  est rendue capturable le temps de sa propre image et de la 2e image de zone. L'activation
  est rendue par `--activation-thief`, `NSApp.deactivate()` laissant la build active.

### Étape 2 du 12 décembre 2026 : apps changées en direct

Démo `--share-demo --share-focus` avec Slack, Firefox et les 2 apps d'essai du lot 3. La
1re app d'essai est relancée sans activation, ajoutée à la liste par `updateFocusApps`,
montrée, puis retirée. Aucune app de l'utilisateur n'a été activée. Images dans
`scratchpad/lot4/apps/`.

Mesures du passage après les corrections. « Filtre » : la fenêtre posée dans le filtre
(`focusShown`) quitte l'app retirée. « Image » : la 1re image postée sur la scène et la
fenêtre témoin qui n'est plus celle de l'app retirée, reconnue à sa couleur unie, et la
dernière image de l'app retirée.

| Cas | Filtre | Image | Après |
|---|---|---|---|
| retrait seul (`retrait-avant.png`, `retrait-apres.png`) | 104 ms | 122 ms, dernière image de l'app à 54 ms | jamais revenue |
| retrait puis, 30 ms après, signal `.app` de l'app retirée | 100 ms | 127 ms, dernière à 59 ms | jamais revenue |
| retrait puis, 30 ms après, demande de sa fenêtre | 103 ms | 124 ms, dernière à 56 ms | jamais revenue |
| relance du flux en cours, retrait 10 ms après | 3 ms | 14 ms, image noire, puis Slack à 167 ms | jamais revenue |
| mise à jour de sa 2e fenêtre en cours, retrait 140 ms après la demande | 60 ms | 103 ms, dernière à 34 ms | jamais revenue, 2e fenêtre refusée |

Le 1er passage, avant les corrections, ne mesurait que le filtre : 69 à 125 ms, et 1 ms
pour la relance, où seul le filtre était vidé, l'image figée de l'app retirée restant à
l'écran jusqu'à la 1re image du nouveau flux.

- Retrait seul : même flux, état `sharing` tout du long, 19 images reçues pendant la
  mesure. L'image passe à Slack (`retrait-apres.png`, Slack centré, 1374 × 1079 px), la
  fenêtre la plus en avant des apps restantes. Une fenêtre de l'app retirée demandée
  ensuite est refusée, l'image reste.
- Dans aucun cas l'app retirée ne revient après avoir quitté l'image (historique horodaté
  de chaque fenêtre posée et de chaque image postée, relu après chaque cas).
- Délai : pas de regroupement de 100 ms après un changement de liste, il reste la lecture
  du contenu (57 à 100 ms) et `updateContentFilter` (32 à 44 ms).
- Fenêtre de choix en mode « Apps » dessinée hors écran (`choix-des-apps-edition.png`) :
  « Appliquer », texte propre au mode, apps du partage cochées, app retirée décochée.
- Rejoués avec la build finale : `--share-demo` seul (« whole region », 146 images en
  10,23 s, garée puis 320 × 200, étapes de la scène réduite identiques à l'étape 1),
  `--share-apps` avec la zone du lot 2 (mêmes filtres, restrictions en 187 et 101 ms,
  élargissement regroupé en 435 ms, voir section 7 pour `noir-sans-mire.png`),
  `--share-focus` (changements en 207 à 248 ms, relances en 140 et 148 ms, 0 suivi et
  0 observateur Accessibilité à l'arrêt), `--capture-share-test --share-focus
  --steal-activation` (3 images de 640 × 360 px sur 3, partages restés `sharing`, 31 et
  32 images reçues pendant l'étape). Réglages de l'app installée identiques avant et
  après, aucun processus de démo restant.

Décisions prises seul :
- Nouvelle demande `FocusTarget.check` : le contrôle mis en file par un changement de
  liste. Il ne remplace pas une demande déjà en attente (`focusWanted ?? .check`), il ne
  change rien si la fenêtre montrée passe le contrôle, et ne sort pas du noir.
- `requestFocus(_:immediate:)` : le regroupement de 100 ms démarre, comme au lot 3, une
  fois la mise à jour en cours finie. `immediate` l'annule, même déjà commencé.
- Échec avec une fenêtre qui ne passe plus le contrôle : noir. Si le noir échoue, une
  fenêtre disparue relance le flux comme au lot 3, une fenêtre encore là (app retirée)
  arrête le partage avec « Partage arrêté : l'image n'a pas pu quitter une app retirée ».
- En fin de démarrage et de relance du flux, une liste changée pendant `startCapture`
  déclenche un contrôle immédiat. Au démarrage, ce cas ne peut pas arriver aujourd'hui
  (changement refusé hors de l'état `sharing`), la relecture est gardée par sécurité.
- Le réglage `regionShare.focusApps` prend la nouvelle liste triée par identifiant. La
  démo ne l'écrit pas.
- Le suivi n'envoie le signal d'une app active que si elle vient d'être ajoutée. Une app
  retirée encore observée cesse de l'être.
- Le pop-up s'appelle « Apps partagées » en mode « Apps ». Il se ferme quand l'état du
  partage quitte `sharing`, et le pop-up de départ quand un partage démarre ou tourne.
- Bouton « Apps » : dans le volet, sur la ligne de l'état à côté de « Arrêter ». Dans le
  popover, en tête de la 2e ligne.
- Démo : relance du flux simulée par `demoRestartFocusStream`, une seule, la règle des
  2 arrêts inexpliqués en 5 s restant en vigueur.

### À essayer à l'écran

Les essais 1 à 8 de la section 6, et en plus :
- le clic et le glisser réels sur la fenêtre témoin, sa place retrouvée après un
  redémarrage de Multitool,
- l'affichage du popover et du volet pendant un partage, scène devant, réduite et garée,
- « Apps » avec une app choisie qui tourne sans fenêtre : sa tuile doit rester cochée,
- l'icône du Dock cliquée scène réduite, Multitool déjà actif ou non.

### Corrections après relecture

Relecture indépendante du 12 décembre 2026 : aucun bloquant, aucune fuite durable,
2 défauts et 1 point à vérifier.
- `focusFailed`, contenu illisible : la fenêtre montrée était traitée comme hors liste, et
  le partage pouvait s'arrêter en parlant d'une app retirée sans retrait. Corrigé : sans
  contenu lisible, la décision repose sur la liste en vigueur et l'app de la fenêtre
  montrée, retenue à sa pose. App toujours choisie et fenêtre encore là : image gardée,
  comme au lot 3. App retirée : noir, sinon arrêt avec « l'image n'a pas pu quitter une app
  retirée ». Le message d'arrêt ne parle d'app retirée que dans ce cas, sinon « la fenêtre
  montrée n'a pas pu être remplacée par l'image noire ».
- Relance du flux : la scène et la fenêtre témoin gardaient la dernière image de l'ancien
  flux jusqu'à la 1re du nouveau, même d'une app retirée. Corrigé : image noire posée dès
  qu'une relance commence alors que l'app de la fenêtre montrée n'est plus choisie, et dès
  qu'un retrait survient pendant une relance. Mesuré : image noire 14 ms après le retrait.
- Réduction : le filtre qui doit lister la fenêtre témoin est demandé sans les 300 ms de
  regroupement.
- `noir-sans-mire.png` : comparaison avec la 0.14.1 construite à part, voir section 7.

