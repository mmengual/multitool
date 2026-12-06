# Brief : Captures d'écran, lot 1 (capture d'image, stockage, fenêtre historique)

Branche `screenshot`, créée depuis `main` (0.7.0, `fa20fed`). Cible : macOS 27.2.
Décisions de Maxime du 6 décembre 2026 (demandes Enba n° 1362 à 1366) :

- le screenshotter est un module de Multitool,
- une seule fenêtre réunit l'historique par date et la capture sélectionnée, et
  s'ouvre à chaque capture,
- toute capture reste dans la galerie, un fichier n'est écrit qu'à la demande,
- l'animé (lots 3 et 4) sortira en GIF ou en MP4, choisi à l'export,
- la version minimale de macOS passe de 13 à 14.

Le plan complet du module est dans `docs/ROADMAP.md`, section 4.

## 1. Ce que l'existant impose

| Constat (code de la 0.7.0, ce Mac) | Conséquence |
|---|---|
| `HotKeyCenter` (`Core/HotKey.swift`) enregistre les raccourcis par `RegisterEventHotKey`, qui répond `noErr` même quand une autre app ou macOS tient déjà la combinaison. | Un raccourci pris ailleurs ne se détecte pas à l'enregistrement. Le module lit le réglage de macOS pour prévenir (3.5). |
| Sur ce Mac, les raccourcis `⇧⌘3` et `⇧⌘4` de macOS sont déjà coupés (`com.apple.symbolichotkeys`, identifiants 28 et 30), `⇧⌘5` (184) est actif. Shottr tourne et tient probablement `⇧⌘3` et `⇧⌘4`. | L'essai à l'écran demande de quitter Shottr. Multitool n'écrit pas dans les raccourcis de macOS à ce lot : il prévient et ouvre Réglages Système. |
| `RegionSelector` (`RegionShare/RegionSelector.swift`) choisit `NSScreen.main`, refuse une zone de moins de 40 × 30 points et ne dit pas sur quel écran la zone a été prise. | Il reçoit 2 paramètres, l'écran et la taille minimale, sans changer le comportement de Partage de zone. |
| `SCScreenshotManager` (capture d'une image) existe depuis macOS 14. `Package.swift` et `scripts/build-app.sh` visent macOS 13. | Les 2 passent à 14, et `scripts/release.sh` ligne 116 passe `sparkle:minimumSystemVersion` de `13.0` à `14.0`, sinon un Mac en macOS 13 télécharge une app qu'il ne peut pas lancer. |
| Avec une cible macOS 14, 2 API deviennent dépréciées : `NSApp.activate(ignoringOtherApps:)` (`Core/DockPresence.swift:21`, `App/AppDelegate.swift:218`, `Updates/UpdateController.swift:101`, `RegionShare/RegionSelector.swift:38`) et `.onChange(of:) { x in }` (`Clipboard/ClipboardPanelView.swift:37` et `:71`). | Le lot 1a migre les 2 `.onChange`. Les `activate(ignoringOtherApps:)` restent : `activate()` laisse l'app au premier plan décider, et une fenêtre ouverte par un raccourci global pourrait rester derrière. Les avertissements de dépréciation correspondants sont admis. |
| `DockPresence` (`Core/DockPresence.swift`) fait passer l'app en app normale tant qu'une fenêtre est ouverte, pour `.monitor` et `.settings`. | Il gagne le cas `.captures`. |
| Le menu Édition porte `⌘C` et `⌘A` (`App/AppDelegate.swift:273-275`). | Le clavier de la fenêtre passe par un moniteur local filtré sur `event.window`, sur le modèle de `Clipboard/ClipboardPanel.swift:157-193`. |
| `ClipboardStore` range ses données dans `~/Library/Application Support/Multitool/Clipboard/`, lisible par le seul compte, avec un index JSON et une sauvegarde différée. | `CaptureStore` reprend ce modèle dans `Captures/`. |
| `ClipboardModule` montre le câblage d'un module : rien ne démarre quand le réglage est coupé. | `ScreenshotModule` suit le même schéma. |
| Le presse-papiers de Multitool enregistre toute image copiée. | Une capture copiée par `⌘C` entre aussi dans l'historique du presse-papiers. Accepté, rien à faire. |

## 2. Périmètre

Dans le lot :

- capture du plein écran et d'une zone, sur l'écran où se trouve le pointeur,
- stockage des captures et rétention,
- fenêtre unique : historique par jour à gauche, aperçu à droite,
- `⌘C`, Échap, `⌘⌫`, `⌘S`, glisser vers une autre app, sélection multiple, épingle,
- 3 raccourcis globaux, page de réglages, ligne dans le popover.

Hors du lot : annotations (lot 2), enregistrement animé (lot 3), montage (lot 4),
capture d'une fenêtre, floutage, recadrage, écriture dans les raccourcis de macOS.

## 3. Conception

Nouveau dossier `Sources/Multitool/Screenshot/`. Interface en français, code et
commentaires en anglais, composants et tokens d'Orbe (`UI/Orbe.swift`), aucune
couleur ni taille écrite en dur. Aucune dépendance nouvelle.

### 3.1 Réglages (`Core/Settings.swift`, `Core/HotKey.swift`)

| Propriété | Clé | Défaut |
|---|---|---|
| `screenshotEnabled: Bool` | `screenshot.enabled` | `false` |
| `screenshotFullScreenHotKey: KeyCombo?` | `screenshot.fullScreenHotKey` | `⇧⌘3` |
| `screenshotRegionHotKey: KeyCombo?` | `screenshot.regionHotKey` | `⇧⌘4` |
| `screenshotGalleryHotKey: KeyCombo?` | `screenshot.galleryHotKey` | `⇧⌘2` |
| `screenshotRetentionDays: Int` | `screenshot.retentionDays` | `30`, `0` = toujours |
| `screenshotMaxGigabytes: Int` | `screenshot.maxGigabytes` | `2`, `0` = sans limite |

Le module est coupé par défaut : une mise à jour ne doit pas prendre `⇧⌘3` à l'outil
de capture déjà en place. Les raccourcis se chargent comme `clipboardHotKey` (un
`null` stocké veut dire « effacé exprès »). Les défauts s'ajoutent à `KeyCombo` à côté
de `defaultClipboard` : `kVK_ANSI_3` (20), `kVK_ANSI_4` (21), `kVK_ANSI_2` (19), avec
`cmdKey | shiftKey`. Un changement de `screenshotRetentionDays` ou de
`screenshotMaxGigabytes` relance `prune()`, comme `ClipboardStore.swift:73-76`.

### 3.2 Capture (`Screenshot/CaptureEngine.swift`)

```swift
enum CaptureError: Error { case noPermission, noDisplay, cancelled, failed(String) }

@MainActor
enum CaptureEngine {
    /// The screen under the pointer, or the main screen.
    static func targetScreen() -> NSScreen
    /// `region` is in display-local top-left points, nil = the whole display.
    /// `excluding`: window numbers of Multitool windows to leave out of the image.
    static func capture(screen: NSScreen, region: CGRect?, excluding: [CGWindowID]) async throws -> CGImage
}
```

- `SCShareableContent` lu avec `onScreenWindowsOnly: false` donne l'écran (`SCDisplay`
  de même `displayID`) et les fenêtres à exclure : la fenêtre de captures, seulement
  cachée, reste ainsi exclue. Le sélecteur de zone n'a pas à être exclu, sa fenêtre est
  déjà retirée de l'écran quand `onComplete` est appelé. `SCContentFilter(display:excludingWindows:)`, pas d'exclusion de toute
  l'app : l'icône de Multitool dans la barre des menus doit rester dans l'image.
- `SCStreamConfiguration` : `sourceRect` en points, origine en haut à gauche, arrondi
  sur la grille de pixels, `width` et `height` en pixels (points × `backingScaleFactor`), `showsCursor = false`, `captureResolution = .best`.
- Sans l'autorisation Enregistrement de l'écran : `CGRequestScreenCaptureAccess()`,
  ouverture des réglages sur la page Autorisations, pas de capture.
- `RegionSelector` : `show(on screen: NSScreen? = nil, minimumSize: CGSize = CGSize(width: 40, height: 30))`.
  Le module a sa propre instance de `RegionSelector` et passe l'écran du pointeur et
  4 × 4. `RegionShareController` garde l'appel sans argument (`RegionShareController.swift:60`).

### 3.3 Stockage (`Screenshot/CaptureStore.swift`)

```swift
struct CaptureItem: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case image, animation }   // animation: lot 3
    let id: UUID
    var kind: Kind
    var createdAt: Date
    var fileName: String        // "Capture 2026-12-06 à 15.17.32.png"
    var pixelWidth: Int
    var pixelHeight: Int
    var scale: Double           // 2 on a Retina display
    var byteSize: Int64
    var pinned: Bool
}

@MainActor
final class CaptureStore: ObservableObject {
    static let shared: CaptureStore
    @Published private(set) var items: [CaptureItem]          // newest first
    func add(image: CGImage, scale: Double) async -> CaptureItem?   // encodes PNG and thumbnail off the main thread
    func fileURL(for item: CaptureItem) -> URL                 // the file to copy, drag or export
    func thumbnailURL(for item: CaptureItem) -> URL
    func togglePin(_ item: CaptureItem)
    func delete(_ items: [CaptureItem])
    func prune()                                               // retention, pinned items kept
    func saveNow()
}
```

- Disque : `~/Library/Application Support/Multitool/Captures/index.json` et un dossier
  par capture, `Captures/<uuid>/`, qui contient le fichier nommé `fileName` et
  `thumb.png` (320 pixels au plus grand côté). Le lot 2 y ajoutera `edits.json`, le
  lot 3 l'original vidéo. Le fichier principal d'un dossier est le seul qui n'est ni
  `thumb.png` ni `edits.json`.
- `fileName` est unique dans le magasin : 2 captures dans la même seconde donnent
  « … 15.17.32.png » et « … 15.17.32 2.png ».
- L'encodage du PNG et de la vignette se fait hors du fil principal : sur un écran 5K
  il approche la seconde et `HangWatchdog` le signalerait.
- La place occupée compte le dossier entier, vignette comprise.
- Dossiers en `0700`, fichiers en `0600`, comme le presse-papiers.
- Le PNG porte la résolution (`kCGImagePropertyDPIWidth` = 72 × `scale`) pour qu'une
  capture Retina se colle à sa taille en points.
- `prune()` au démarrage du module et après chaque ajout : retire les captures non
  épinglées plus vieilles que `screenshotRetentionDays`, puis les plus anciennes tant
  que le total dépasse `screenshotMaxGigabytes`.
- À chaque chargement, l'index est rapproché des dossiers présents : l'index est
  sauvegardé en différé, donc un arrêt brutal laisse des dossiers sans entrée. Un
  dossier sans entrée est repris (`createdAt` = date du fichier, dimensions et `scale`
  lus par `CGImageSource`, `pinned` à `false`), une entrée sans fichier est retirée. Un
  index illisible se reconstruit de la même façon.

### 3.4 Fenêtre (`Screenshot/CaptureWindow.swift`, `Screenshot/CaptureWindowView.swift`)

```swift
@MainActor
final class CaptureWindowController {
    static let shared: CaptureWindowController
    func show(selecting id: UUID? = nil)   // nil keeps the selection, or picks the newest
    func hide()
    var isVisible: Bool { get }
    var windowNumber: CGWindowID? { get }
}

@MainActor
final class CaptureWindowModel: ObservableObject {
    @Published var selection: Set<UUID>
    var days: [(title: String, items: [CaptureItem])]   // "Aujourd'hui", "Hier", then the date
    func copySelectionAndClose()
    func saveSelection()
    func deleteSelection()
    func togglePinSelection()
    func move(_ delta: Int, extending: Bool)
}
```

- Fenêtre normale, redimensionnable, taille et position mémorisées. Elle active l'app
  comme le font le moniteur et les réglages (app normale tant qu'elle est ouverte,
  voir comment `UI/SettingsWindow.swift` et `UI/Monitor/MonitorWindow.swift` le font,
  et réutiliser `DockPresence` avec un cas `.captures`). Cacher la fenêtre le temps
  d'une capture se fait par `orderOut`, sans `windowClosed`, sinon l'icône du Dock
  disparaît et revient à chaque capture d'une série. Échap et `⌘C` ferment vraiment
  (`close()`, `windowClosed`).
- Colonne de gauche : une `NSCollectionView` hébergée dans SwiftUI, qui porte la
  sélection multiple, les flèches, `⌘A` et le glisser de plusieurs fichiers (`.onDrag`
  de SwiftUI ne porte qu'un élément). Vignettes groupées par jour, dimensions et heure sous chaque
  vignette, pastille d'épingle. Clic sélectionne, `⌘` clic et `⇧` clic étendent,
  `↑` `↓` naviguent, `⌘A` sélectionne tout.
- À droite : l'image ajustée à la place disponible, jamais agrandie au-delà de sa
  taille réelle, et une ligne d'information (dimensions en pixels, poids, date).
  Plusieurs captures sélectionnées : leur nombre et leur poids total.
- Barre d'actions : Copier, Enregistrer, Épingler, Supprimer, avec leur raccourci.
- Historique vide : un texte qui donne les 2 raccourcis de capture.
- Clavier : `⌘C` copie et ferme, Échap ferme, `⌘⌫` supprime sans confirmation,
  `⌘S` enregistre, `⌘P` épingle. Un seul routeur clavier pour la fenêtre : un moniteur
  local filtré sur `event.window`, qui passe avant le menu Édition.
- Copie : 1 image, le presse-papiers reçoit les données PNG et TIFF et l'URL du
  fichier. Plusieurs, les URL des fichiers.
- `⌘S` : `NSSavePanel` pour 1 capture, choix d'un dossier pour plusieurs. Un fichier du
  même nom déjà présent dans le dossier n'est jamais écrasé : suffixe ` 2`, ` 3`.
- Glisser : depuis une vignette ou l'aperçu, l'URL du fichier, par une source AppKit
  (`NSDraggingSource`, un `NSDraggingItem` par URL). Une vignette de la sélection
  glisse toute la sélection. Le masque d'opération est limité à `.copy` : un
  déplacement vers le Finder sortirait le fichier de `Captures/<uuid>/`.
- La sélection suit les suppressions : après `⌘⌫`, la capture voisine est sélectionnée.

### 3.5 Module (`Screenshot/ScreenshotModule.swift`, `Screenshot/SystemShortcuts.swift`)

```swift
@MainActor
final class ScreenshotModule {
    static let shared: ScreenshotModule
    func start()                 // called by AppDelegate, like ClipboardModule
    func stop()
    func captureFullScreen()
    func captureRegion()
    func openGallery()
}

enum SystemShortcuts {
    /// True when macOS still owns this combination (com.apple.symbolichotkeys).
    static func isHeldByMacOS(_ combo: KeyCombo) -> Bool
}
```

- Module coupé : aucun raccourci enregistré, fenêtre fermée. Les captures restent sur
  le disque.
- Une capture à la fois : la garde couvre toute la capture, de la pression du raccourci
  à l'ajout au magasin.
- Déroulé d'une capture : cacher la fenêtre si elle est visible, capturer en excluant
  son numéro de fenêtre (le sélecteur est déjà retiré de l'écran, voir 3.2), ajouter au `CaptureStore`, rouvrir la
  fenêtre sur la nouvelle capture. Une zone annulée par Échap rouvre la fenêtre si
  elle était visible, sans rien ajouter.
- Série : le raccourci marche fenêtre ouverte, sans la fermer à la main.
- `SystemShortcuts.isHeldByMacOS` lit `AppleSymbolicHotKeys`, en lecture seule : une
  entrée `enabled` dont `parameters[1]` est le même code de touche et dont
  `parameters[2]`, masqué sur les 4 bits de modificateur, vaut les mêmes modificateurs.
  `KeyCombo.modifiers` est en Carbon et `parameters[2]` à la manière de `NSEvent`, d'où
  la table : `cmdKey` 0x100 = 0x100000, `shiftKey` 0x200 = 0x20000, `optionKey` 0x800 =
  0x80000, `controlKey` 0x1000 = 0x40000. Les entrées absentes du fichier comptent
  comme actives avec leur valeur d'origine : 28 = `[51, 20, 0x120000]`,
  30 = `[52, 21, 0x120000]`, 184 = `[53, 23, 0x120000]`.
- `App/Log.swift` gagne une catégorie `Log.screenshot`.

### 3.6 Intégration

- `App/AppDelegate.swift` : `ScreenshotModule.shared.start()` et `stop()` à côté de
  ceux du presse-papiers. 2 options de développement, qui marchent module coupé :
  `--captures` ouvre la fenêtre, `--capture-full` prend une capture plein écran au
  lancement puis ouvre la fenêtre dessus.
- `UI/SettingsWindow.swift` : page `screenshot`, titre « Captures d'écran », dans
  `SettingsCatalog`, avec son interrupteur.
- `UI/Panes/ScreenshotPane.swift` : interrupteur, les 3 `HotKeyRecorder`, rétention
  (jours, Go), place occupée sur le disque avec un bouton « Vider la galerie » (garde
  les épinglées, confirmation), état de l'autorisation Enregistrement de l'écran. Sous
  un raccourci que macOS tient encore : un avertissement et un bouton qui ouvre
  Réglages Système (`Permissions.openKeyboardSettings()`).
- `UI/PopoverView.swift` : une ligne « Captures d'écran » avec l'état, le bouton
  « Ouvrir » et l'interrupteur, sur le modèle du presse-papiers.
- `README.md` : tableau des modules, utilisation, options de développement,
  organisation du code. `docs/ROADMAP.md`, section 4 : état du lot.

## 4. Découpage

| Lot | Contenu | Fichiers |
|---|---|---|
| 1a | Réglages, capture, stockage, fenêtre, module, version minimale, `--captures` | `Screenshot/*` (6 nouveaux), `Core/Settings.swift`, `Core/HotKey.swift`, `Core/DockPresence.swift`, `App/Log.swift`, `RegionShare/RegionSelector.swift`, `App/AppDelegate.swift`, `Package.swift`, `scripts/build-app.sh`, `scripts/release.sh`, et les 2 `.onChange` dépréciés (`Clipboard/ClipboardPanelView.swift`) |
| 1b | Page de réglages, catalogue, popover, README, feuille de route | `UI/Panes/ScreenshotPane.swift` (nouveau), `UI/SettingsWindow.swift`, `UI/PopoverView.swift`, `README.md`, `docs/ROADMAP.md` |

## 5. Terminé quand

- `swift build` passe sans avertissement nouveau, `./scripts/build-app.sh` produit l'app.
- `Multitool.app/Contents/MacOS/Multitool --captures` ouvre la fenêtre, vide puis
  avec des captures.
- `--capture-full` ajoute une capture dans la fenêtre et dans `Captures/`, et la
  fenêtre de Multitool n'est pas dans l'image. La capture de zone et les raccourcis
  s'essaient à l'écran (section 6), après
  `defaults write com.mmengual.multitool screenshot.enabled -bool true`.
- Module coupé : aucun raccourci enregistré.

## 6. À essayer à l'écran par Maxime

- `⇧⌘3` et `⇧⌘4` arrivent à Multitool une fois Shottr quitté.
- `⌘C` puis `⌘V` dans Teams, Mail et Notion : l'image se colle à la bonne taille.
- Glisser une capture, puis une sélection de 3 captures, vers le Finder et vers Teams.
- Série de 5 captures de zone sans fermer la fenêtre.
- 2 écrans : la capture se fait sur l'écran du pointeur.

## 7. Mineurs notés, sans correction

- Sur AZERTY, `displayString` affiche `⇧⌘"` pour `⇧⌘3` (`HotKey.swift:84`) : le texte
  de l'historique vide le montrera ainsi.
- Les fichiers copiés ou exportés gardent les droits `0600`.
