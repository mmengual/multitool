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

À remplir.

## 8. Mesures et décisions prises pendant la réalisation

À remplir.
