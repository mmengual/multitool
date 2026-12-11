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

À remplir.

## 8. Mesures et décisions prises pendant la réalisation

À remplir.
