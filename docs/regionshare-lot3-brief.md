# Brief : Partage, lot 3 (apps suivies au focus)

Branche `regionshare-lot3`, à créer depuis `main` (0.13.0, `59c0da3`). Cible : macOS 27.2,
minimum macOS 14. Accord de Maxime du 11 décembre 2026 (n° 1646).

Demande de Maxime du 11 décembre 2026, après essai de la 0.13.0 : un bouton « Partager des
apps », un pop-up avec les apps ouvertes en tuiles à icône, sélection multiple, puis un
partage de fenêtre dynamique. La scène montre la fenêtre qui a le focus, tant qu'elle
appartient à une app choisie, où qu'elle soit à l'écran. Décision n° 1645 : quand le focus
passe sur une app non choisie, la scène garde la dernière fenêtre partagée, en direct.

## 1. Ce que l'existant impose

- La sortie est la scène, une fenêtre normale et visible que Meet ou Teams partagent
  (lot 1). L'app de visio la capture à sa taille en pixels : une scène qui change de
  taille fait sauter l'image chez les participants.
- Le partage actuel part d'une zone tracée sur un écran, limitée ou non aux apps cochées
  (lot 2, réglages `regionShare.apps` et `regionShare.appsOnly`).
- ScreenCaptureKit capture une fenêtre seule par
  `SCContentFilter(desktopIndependentWindow:)` : l'image ne dépend ni de sa place, ni de
  son écran, ni de ce qui la recouvre. Les menus déroulants et les info-bulles sont
  d'autres fenêtres : ils n'y sont pas. Limite acceptée, c'est celle du partage d'une
  fenêtre dans Meet.
- Multitool a déjà la permission Accessibilité (module de déplacement des fenêtres).
- Non vérifié sur macOS 27 : `updateContentFilter` d'une fenêtre vers une autre sans
  couper le flux, et le rendu d'une fenêtre dans une image de taille fixe
  (`scalesToFit`, `preservesAspectRatio`).

## 2. Périmètre

Dans le lot :
- un 2e mode de partage, « Partager des apps », à côté de « Partager une zone »,
- le pop-up de choix des apps,
- le suivi du focus, limité aux apps choisies,
- une scène de taille fixe.

Hors du lot : menus déroulants dans l'image, changement des apps choisies pendant un
partage (il faut arrêter et repartager), raccourci, pause, cadre, son.

Le partage d'une zone et son interrupteur « Limiter aux apps cochées » ne changent pas.

## 3. Conception

### 3.1 Pop-up de choix (`RegionShare/AppPicker.swift`, nouveau)

- Fenêtre flottante centrée sur l'écran sous le pointeur, titre « Partager des apps ».
- Une tuile par app qui a une fenêtre (même liste que le volet du lot 2, Multitool
  exclu) : icône de 48 points, nom dessous, triées par nom. Un clic coche ou décoche, la
  tuile cochée porte l'accent d'Orbe.
- Les apps cochées la dernière fois (`regionShare.focusApps`) sont précochées.
- Boutons « Annuler » (aussi `esc`) et « Partager » (aussi `↩`), ce dernier inactif sans
  app cochée.

### 3.2 Source du partage (`RegionShare/RegionShareController.swift`)

```swift
enum ShareSource: Equatable {
    case region(CGRect, screen: CGDirectDisplayID)   // lots 1 and 2
    case focus(apps: Set<String>)                    // bundle identifiers
}
```

- `startFocusShare(apps:)` ouvre la scène et démarre le flux sur la fenêtre de départ :
  la fenêtre la plus en avant parmi celles des apps choisies.
- Image de taille fixe, en 16:9, d'après « Hauteur maximale » : 1920 × 1080 pour 1080,
  2560 × 1440 pour 1440 et pour « Écran ». La fenêtre y est ajustée sans déformation, sur
  fond noir.
- La scène prend cette taille une fois, divisée par l'échelle de son écran, et n'en change
  plus pendant le partage.

### 3.3 Suivi du focus (`RegionShare/FocusTracker.swift`, nouveau)

- Écoute `NSWorkspace.didActivateApplicationNotification`, et, pour l'app active si elle
  est choisie, le changement de fenêtre principale par Accessibilité
  (`kAXFocusedWindowChangedNotification`, `kAXMainWindowChangedNotification`).
- À chaque signal : si l'app active est choisie, la fenêtre visée est sa fenêtre la plus
  en avant (premier résultat de `CGWindowListCopyWindowInfo(.optionOnScreenOnly)` pour son
  processus, niveau 0, au moins 100 × 100 points). Sinon, rien ne change.
- La fenêtre visée, si elle diffère de la fenêtre montrée, est posée par
  `updateContentFilter`. Les signaux rapprochés sont regroupés, le compteur de session
  protège d'un partage arrêté.
- Sans Accessibilité : le suivi marche d'une app à l'autre, pas d'une fenêtre à l'autre
  dans la même app. Le volet le dit.

### 3.4 Garantie de confidentialité

- Seule une fenêtre d'une app choisie peut être posée dans le filtre. Aucun repli sur un
  écran, une zone ou une autre app.
- La fenêtre montrée se ferme ou son app quitte : la scène passe à la fenêtre la plus en
  avant des apps choisies, sinon à une image noire, sans arrêter le partage.
- Un échec de `updateContentFilter` garde la fenêtre précédente si elle existe encore,
  sinon image noire.

### 3.5 Interface (`UI/Panes/ScreenPanes.swift`, `UI/PopoverView.swift`)

- Popover et volet : 2 boutons, « Partager des apps » et « Partager une zone ». Pendant un
  partage d'apps, le résumé donne l'app montrée (« Firefox, parmi 3 apps »).
- La note du volet dit que les menus déroulants n'apparaissent pas dans ce mode.

### 3.6 Option de développement (`App/AppDelegate.swift`)

`--share-demo --share-focus <bundle id,...>` : démarre un partage d'apps sans pop-up,
enregistre l'image de la scène sur la fenêtre de départ, fait poser la fenêtre d'une 2e app
choisie par le même chemin que le suivi (sans activer l'app de l'utilisateur), enregistre
une 2e image, et note si le flux est resté ouvert et le délai du changement.

### 3.7 Documentation

`README.md`, `docs/ROADMAP.md` section Partage.

## 4. Fichiers et découpage

Un passage, 2 fichiers nouveaux et 5 modifiés. Ordre imposé : la capture d'une fenêtre, le
changement de fenêtre et `--share-focus` d'abord, avec les 2 images. Si le changement de
fenêtre coupe le flux ou si l'image de taille fixe se déforme, arrêt et retour à Maxime
avant le pop-up et le suivi.

## 5. Terminé quand

- `swift build -c release` passe sans avertissement nouveau.
- Les 2 images de `--share-focus` montrent chacune une fenêtre entière, non déformée, sur
  fond noir, dans une image de la taille fixe.
- Le changement de fenêtre ne coupe pas le flux, délai noté.
- `--share-demo` sans option et `--share-apps` donnent les mêmes résultats qu'en 0.13.0.
- Relecture indépendante faite sur la garantie de la section 3.4 et le cycle de vie du
  suivi, corrections appliquées.

## 6. À essayer à l'écran par Maxime

1. « Partager des apps », cocher 3 apps, « Partager », cliquer la scène dans Meet : la
   fenêtre active est visible en entier.
2. Passer d'une app choisie à une autre, sur des écrans différents : l'image suit.
3. Passer sur une app non choisie : l'image reste sur la dernière fenêtre, qui vit encore.
4. Changer de fenêtre dans la même app (2 fenêtres de navigateur) : l'image suit.
5. Fermer la fenêtre montrée : l'image passe à une autre fenêtre choisie, ou au noir.
6. Une fenêtre étroite ou très large : noter si les bandes noires gênent.
7. Une app en plein écran parmi les apps choisies : noter ce que montre la scène.

## 7. Mineurs notés, sans correction

- Agrandissement : `scalesToFit` agrandit aussi les petites fenêtres pour remplir l'image.
  Slack (1180 × 1037 points, écran en échelle 1) est agrandi 1,04 fois en 1080 et 1,39 fois
  en 1440, la fenêtre d'essai de 600 × 632 points 1,71 fois en 1080. Une fenêtre de
  600 × 430 points le serait 2,5 fois, donc floue. Décision du 11 décembre 2026 : gardé.
- Pointeur sur l'image noire : le filtre noir (écran sans aucune app) dessine le pointeur.
  Une tache de 8 à 12 × 11 à 23 px suit le pointeur sur tout l'écran. Non corrigé.
- En 1440, sur un écran en échelle 1, la scène fait 2560 × 1440 points et dépasse la
  hauteur visible de l'écran de 34 pouces. C'est déjà le cas au lot 1 avec « Écran ». Non
  corrigé.
- Image noire : une app choisie qui ouvre une fenêtre pendant le noir n'apparaît qu'une
  fois qu'elle prend le focus.
- Les images de la scène capturées par la démo ont leur 1re ligne noire (contenu de
  1079 lignes sur 1080), probablement le bord de la barre de titre.
- Démo : le dessin hors écran de la fenêtre de choix (`ImageRenderer`) la rend assombrie,
  comme une fenêtre inactive, et liste « Multitool », l'instance installée, parce que la
  build de démo n'a pas d'identifiant de bundle. L'app installée s'exclut.
- Popover hors partage : les 2 boutons sont sur une 2e ligne, la ligne du module étant
  trop étroite pour eux.

Relevés par la relecture indépendante, sans correction :
- Fenêtre de choix restée ouverte pendant qu'un partage de zone démarre : « Partager »
  enregistre le choix et ferme, sans rien lancer ni rien dire (`AppPicker.swift`, `share`).
- Multitool n'est exclu de la fenêtre de choix que par son identifiant de bundle
  (`ScreenPanes.swift`, `RegionShareApps.withWindows`), d'où la tuile « Multitool » et le
  compteur « 3 apps cochées » de l'image de démo. Limité à la build de démo.
- Les appels Accessibilité du suivi sont synchrones sur le fil principal
  (`FocusTracker.swift`, `observe`) : une app choisie qui ne répond plus peut figer la
  scène le temps du délai d'Accessibilité.

## 8. Mesures et décisions prises pendant la réalisation

### Essais du 11 décembre 2026

Apps de l'essai : Slack et Firefox, sur l'écran principal (34 pouces, échelle 1), plus une
app d'essai écrite pour l'occasion (`local.multitool.sharetest`, hors du dépôt) : 2 fenêtres
qui ne prennent jamais le focus, une large de 1600 × 532 points et une de 600 × 632, fermées
ou quittées sur notification distribuée. Aucune app de l'utilisateur n'a été activée.
Images de la scène capturées comme le fait une app de visio, barre de titre retirée.

| Image | Fenêtre | Dans l'image de 1920 × 1080 |
|---|---|---|
| `depart.png` | Firefox, 2192 × 1127 points, plus large que 16:9 | 1920 × 988 px, centrée, bandes noires de 46 px en haut et en bas. Proportion 1,943 contre 1,945. |
| `changement.png` | Slack, 1180 × 1037 points | 1229 × 1079 px, centrée, bandes de 345 px à gauche et à droite. Proportion 1,139 contre 1,138. |
| `fenetre-large.png` | fenêtre large d'essai | 1920 × 639 px, centrée en hauteur (lignes 220 à 858). |
| `apres-fermeture.png` | fenêtre large fermée | la 2e fenêtre d'essai, 1026 × 1079 px, centrée. |
| `apres-quitter.png` | app d'essai quittée | Firefox, la fenêtre la plus en avant des apps choisies. |
| `noir/apres-quitter.png` | app d'essai seule choisie, quittée | noir, hors pointeur. |

- Changement de fenêtre par `updateContentFilter` : état `sharing` et même objet `SCStream`
  d'un bout à l'autre, 3 à 5 images reçues pendant la mise à jour, 22 à 25 dans les 1,5 s
  suivantes, la 1re de 11 à 76 ms après.
- Délai entre la demande et le filtre posé : 239 à 303 ms sur une vingtaine de
  changements, dont 100 ms de regroupement, 99 à 160 ms de lecture de
  `SCShareableContent` et 34 à 58 ms de `updateContentFilter`. 1 seule mesure à 940 ms,
  la lecture ayant traîné.
- Hauteur 1440 : image de 2560 × 1440, proportions gardées.
- `scalesToFit` et `preservesAspectRatio` ajustent la fenêtre sans déformation mais en haut
  à gauche de l'image. Le `contentRect` de chaque image est en points : une fenêtre de
  Brave sur l'écran Retina donne 860 × 540 avec un facteur 2, pour 1720 × 1080 px.
- Fenêtre montrée fermée : le flux n'est pas coupé. Le serveur de fenêtres ne la liste
  plus, la vérification toutes les 0,5 s la remplace : 562 à 839 ms entre la fermeture et
  la nouvelle fenêtre posée.
- App de la fenêtre montrée quittée : le flux s'arrête 40 ms après, erreur -3815
  « Impossible de trouver des écrans ou des fenêtres à capturer ». Un nouveau flux repart
  dans la même scène en 133 à 195 ms, état `sharing` tout du long.
- Le filtre noir n'envoie aucune image tant que rien ne bouge : au 1er essai, la scène
  gardait l'image de la fenêtre fermée. Corrigé, voir plus bas.
- Fenêtre d'une app hors liste demandée (Aperçu, Claude, Chrome, Brave) : refusée, image
  gardée.
- Suivi appelé comme le ferait macOS, sans activer d'app : une app choisie activée fait
  poser sa fenêtre la plus en avant (243 à 283 ms) et ajoute l'observateur Accessibilité.
  Une app hors liste activée ne fait aucune mise à jour, l'image reste, l'observateur
  Accessibilité est retiré.
- Cycle de vie, lu au journal : à l'arrêt, 2 observateurs `NSWorkspace` retirés, 0 suivi
  vivant, 0 observateur Accessibilité. Un signal envoyé par le suivi arrêté après l'arrêt
  ne fait aucune mise à jour. Au redémarrage du flux, l'ancien suivi est arrêté avant que
  le nouveau parte.
- `--share-demo` seul rejoué : « whole region », 148 images en 10,32 s, scène garée puis
  reconfigurée en 320 × 200, comme en 0.13.0.
- `--share-apps` rejoué avec la zone du lot 2 : mêmes filtres, restrictions posées en 192
  et 154 ms, changements regroupés en 522 ms, `noir-sans-mire.png` entièrement noir.
- `defaults read com.mmengual.multitool` est identique avant et après les essais, sans
  `regionShare.focusApps`. Aucun processus de démo restant.

### Décisions prises seul

- Regroupement des demandes de fenêtre de 100 ms, contre 300 ms au lot 2, pour que
  l'image suive vite le focus.
- L'image noire est le filtre noir du lot 2 (`including: []`) sur l'écran de la scène.
- Le seul point d'entrée d'une fenêtre dans le filtre exige une app choisie, encore
  lancée, une fenêtre de niveau normal, et jamais Multitool. Une fenêtre refusée laisse
  l'image telle quelle.
- Le suivi demande « la fenêtre la plus en avant de ce processus », résolue au moment de
  la mise à jour, après le regroupement : l'ordre des fenêtres a eu le temps de changer.
- Pendant un partage d'apps, un changement de cadence s'applique, un changement de
  hauteur est ignoré.
- Centrage : la scène ne montre que la partie de l'image donnée par le `contentRect` de
  l'image, centrée sans 2e mise à l'échelle (`contentsRect` du calque). Les aperçus du
  volet et du popover font le même calcul en plaçant leur calque d'affichage. Les
  partages de zone n'y passent pas.
- Fenêtre fermée détectée par une vérification toutes les 0,5 s plutôt que par
  l'Accessibilité : elle marche aussi sans la permission et pour les apps en arrière-plan.
- Arrêt du flux pendant un partage d'apps : le flux repart dans la même scène, quelle
  que soit l'erreur, sauf arrêt demandé depuis l'indicateur de macOS. Cause : la
  vérification peut avoir posé une autre fenêtre juste avant l'erreur, la cause n'est donc
  pas vérifiable. Un 2e échec en moins de 5 s arrête le partage avec son message
  (règle revue après relecture, voir plus bas).
- Échec de `updateContentFilter` sur une fenêtre disparue, puis échec du noir : le flux
  repart au lieu d'arrêter le partage.
- Noir posé : Multitool envoie lui-même une image noire à la scène et aux aperçus, et
  la renvoie 0,3 s plus tard si le noir tient encore, au cas où une image de l'ancienne
  fenêtre attendait.
- Observateur Accessibilité seulement pour l'app active quand elle est choisie, retiré
  quand une app non choisie passe devant ou quand l'app quitte.
- Le suivi part avec le partage, avant le flux. Un signal reçu pendant le démarrage est
  rejoué une fois le flux lancé.
- Fenêtre de choix : seules les apps listées sont précochées, une app cochée la dernière
  fois et absente n'est pas partagée sans être vue. 5 colonnes, défilement au-delà de
  3 lignes et demie.
- Volet : la ligne d'état s'appelle « État », « Zone partagée » ou « Apps partagées »
  selon le partage. La section « Autorisation » gagne une ligne « Accessibilité » qui dit
  ce que le suivi perd sans elle. La note des apps cochées commence par « Pour le partage
  d'une zone ».
- Popover : pendant un partage d'apps, la ligne des apps cochées de la zone est masquée.
- Démo : les PNG sont la scène capturée par `SCScreenshotManager`, ce que reçoit l'app de
  visio, et non plus l'image du flux. Options ajoutées : `--share-close-test <app>` et la
  fenêtre de choix dessinée hors écran.
- Réglages : `regionShare.apps` et `regionShare.focusApps` passent par le même nettoyage
  au chargement.

### Corrections après relecture

Relecture indépendante faite le 11 décembre 2026 : aucun bloquant, aucune fuite, 1 défaut
et 4 mineurs. Défaut : la limite « 2e arrêt du flux en moins de 5 s » arrêtait le partage
quand 2 apps montrées quittaient l'une après l'autre, avec le message brut de
ScreenCaptureKit. C'est le geste de fin de démo, et la section 3.4 demande l'inverse.

- Un arrêt du flux s'explique par la fenêtre montrée qui s'en va : fenêtre disparue, app
  qui ne tourne plus, ou fenêtre vue partir ou app vue quitter dans les 2 s précédentes
  (la vérification peut avoir posé une autre fenêtre juste avant l'arrêt). Un arrêt
  expliqué relance toujours le flux. Chaque relance de ce type demande qu'une fenêtre ou
  une app s'en aille, et chaque observation n'explique qu'un seul arrêt : pas de boucle
  de relance possible.
- Un arrêt inexpliqué relance le flux une fois. Le 2e en moins de 5 s arrête le partage
  avec « Partage arrêté : la capture s'est arrêtée 2 fois en 5 s (cause) ».
- Course pendant la relance, corrigée en 3 lignes : la fenêtre de départ est retenue
  avant que le nouveau flux soit visible des mises à jour, et non plus après son
  démarrage. Une fenêtre posée pendant `startCapture` n'est donc plus remplacée par la
  fenêtre de départ dans ce que surveille la vérification. Le noir n'est envoyé que si
  aucune fenêtre n'a été posée entre-temps.
- Démo : `--share-close-test` accepte 2 apps d'essai, chacune fermée ou quittée par sa
  propre notification.

Essai après correction, 2 apps d'essai seules choisies : la 1re montrée quitte, le flux
s'arrête (-3815) et repart en 208 ms sur la fenêtre de la 2e. La 2e quitte 3,1 s plus
tard : arrêt, relance expliquée en 177 ms, image noire (`quit2/apres-quitter-2.png`, noir
hors pointeur). État `sharing` du début à la fin, puis arrêt propre : 0 suivi, 0
observateur Accessibilité, aucune app d'essai ni processus de démo restant.

### À essayer à l'écran

Non vérifiable sans agir sur le poste : la fenêtre de choix en vrai (clics, `esc`, `↩`,
précochage), le suivi au vrai focus d'une app à l'autre et d'une fenêtre à l'autre dans
la même app (notifications Accessibilité réelles), le centrage dans les aperçus du volet
et du popover, et les essais 1 à 7 de la section 6.

Non établi par la relecture, à regarder à l'écran :
- le contenu de l'image noire sur tout l'écran : horloge de la barre des menus,
  notification, centre de contrôle, Spotlight, pointeur posé sur la barre des menus,
- une web app de Chrome (Meet installé comme app) quand Chrome seul est choisi,
- la fenêtre montrée réduite dans le Dock ou passée sur un autre bureau.
