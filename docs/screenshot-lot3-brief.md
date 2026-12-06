# Brief : Captures d'écran, lot 3 (enregistrement animé, lecture, export)

Branche `screenshot-lot3`, créée depuis `main` (0.9.0, `15b2234`). Cible : macOS 27.2,
minimum macOS 14. Décisions de Maxime du 6 décembre 2026 : l'animé est enregistré en
vidéo, puis exporté en GIF ou en MP4, choisi à l'export (n° 1365). Cadrage du lot :
raccourci `⇧⌘5` par défaut, cadre autour de la zone, arrêt par le même raccourci ou par
l'icône de la barre des menus, GIF fabriqué à l'export par l'encodeur de macOS (ImageIO).

Les lots 1 et 2 (`docs/screenshot-lot1-brief.md`, `docs/screenshot-lot2-brief.md`) ont
posé la capture d'image, le stockage, la fenêtre et les annotations. Ce lot ajoute un
second type de capture, l'animé, de l'enregistrement à l'export. Le montage (coupes,
images par seconde, vitesse) est le lot 4.

## 1. Ce que l'existant impose

| Constat (code de la 0.9.0) | Conséquence |
|---|---|
| `CaptureItem.Kind.animation` existe déjà (`CaptureStore.swift:8`), mais tout le code traite un élément comme une image PNG : aperçu décodé par `CGImageSource` (`CaptureWindow.swift:431-466`), copie en données PNG (`:332-350`), panneau `⌘S` limité au PNG (`:352-379`), éditeur d'annotations chargé sur toute sélection simple. | Chaque chemin teste `kind`. Un animé n'a ni annotations ni fichier aplati : `exportURL` rend le fichier d'origine, `setEdits` ne fait rien. |
| Le rapprochement de l'index (`CaptureStore.swift:346-372`) lit un dossier orphelin par `CGImageSource` et classe un fichier non lisible comme « unreadable ». | Un dossier orphelin qui contient un `.mp4` est reconnu comme animé (3.2). |
| `add(image:scale:)` écrit le dossier final d'un coup. Un enregistrement dure : un arrêt brutal laisserait un `.mp4` sans fin, illisible, dans la galerie. | L'enregistrement s'écrit dans `Captures/.recording/`, vidé au chargement, et n'entre dans la galerie qu'une fois le fichier terminé. |
| `RegionShareController` (`RegionShare/RegionShareController.swift:85-171`) montre un `SCStream` sur une zone, à 30 images par seconde, avec son `StreamOutput` privé. | Le lot écrit son propre flux, sans toucher à Partage de zone. Le modèle de configuration sert de référence. |
| `SCRecordingOutput` (enregistrement direct par ScreenCaptureKit) demande macOS 15. | Le fichier est écrit par `AVAssetWriter`, disponible en macOS 14. |
| Le bouton de la barre des menus (`AppDelegate.swift:142-160, 197-206`) reçoit son titre du compteur de frappes filtrées et sa teinte des anomalies, par 2 abonnements séparés. | Pendant un enregistrement, l'icône, le titre et la teinte sont ceux de l'enregistrement. Les 3 sources passent par une seule fonction qui décide de l'affichage. |
| `⇧⌘5` est actif dans macOS sur ce Mac (identifiant 184). `SystemShortcuts` et la page de réglages savent déjà prévenir. | Aucun code nouveau : la ligne du nouveau raccourci passe par `shortcutRow` et `refreshHeld`. |
| `--snapshot` dessine la fenêtre par `cacheDisplay`, qui ne rend pas une couche vidéo. | La lecture ne se vérifie pas par `--snapshot` : seule la présence du lecteur et de la barre d'actions s'y voit. |

## 2. Périmètre

Dans le lot : enregistrement d'une zone en MP4 (H.264, sans son, pointeur visible),
cadre autour de la zone, arrêt au raccourci ou à l'icône, arrêt automatique à 10 minutes,
entrée dans la galerie avec vignette et durée, lecture en boucle dans la fenêtre,
export en MP4 ou en GIF avec le poids affiché avant l'export, 3 largeurs de GIF.

Hors du lot : son, enregistrement de l'écran entier ou d'une fenêtre, compte à rebours,
pause, mise en évidence des clics, annotations sur un animé, coupes, choix des images
par seconde et de la vitesse (lot 4), GIF de plus de 60 secondes.

## 3. Conception

Interface en français, code et commentaires en anglais. L'interface passe par `Orbe`.
Aucune dépendance nouvelle : ScreenCaptureKit, AVFoundation, AVKit, ImageIO.

### 3.1 Enregistrement (`Screenshot/CaptureRecorder.swift`, nouveau)

```swift
struct RecordedMovie: Sendable {
    let url: URL            // finished file, in Captures/.recording/
    let pixelWidth: Int
    let pixelHeight: Int
    let scale: Double       // pixels per point of the recorded region
    let duration: Double    // seconds
}

@MainActor
final class CaptureRecorder: NSObject, ObservableObject {
    static let shared = CaptureRecorder()
    enum State: Equatable { case idle, starting, recording(since: Date), finishing }
    @Published private(set) var state: State = .idle
    static let maximumDuration: TimeInterval = 600

    /// `region`: display-local top-left points. Writes to `destination`.
    /// Throws `CaptureError`. Shows the frame around the region once frames arrive.
    func start(screen: NSScreen, region: CGRect, destination: URL) async throws
    /// Ends the file. nil when nothing was recorded (the file is removed).
    func stop() async -> RecordedMovie?
    /// Called on the main actor when the recording must end without the user:
    /// maximum duration reached, or the stream stopped with an error. The owner calls `stop()`.
    var onInterrupted: (() -> Void)?
}
```

- Flux : `SCStream` sur l'écran de la zone, `sourceRect` = la zone, 30 images par
  seconde (`minimumFrameInterval` 1/30), `pixelFormat` BGRA, `showsCursor = true`,
  `queueDepth` 6, espace colorimétrique sRGB.
- Filtre : `SCContentFilter(display:excludingApplications:exceptingWindows:)` avec
  l'application Multitool (trouvée par `processID == getpid()`). Toutes les fenêtres de
  Multitool, présentes et à venir, sont hors de l'image : le cadre, la galerie rouverte
  pendant l'enregistrement, le popover.
- Taille : la zone est alignée vers l'extérieur sur des pixels entiers, puis largeur et
  hauteur en pixels sont arrondies au nombre pair inférieur (H.264 l'exige). Au-delà de
  3840 × 2160 pixels, l'image est réduite pour tenir dans ce cadre, en gardant ses
  proportions et des dimensions paires (`scalesToFit = true`). `scale` vaut
  `pixelWidth / largeur en points`.
- Fichier : `AVAssetWriter`, type `.mp4`, H.264 profil High, débit moyen
  `min(max(pixels × 3, 2 000 000), 16 000 000)` bits par seconde, 1 image clé toutes les
  2 secondes au plus, `expectsMediaDataInRealTime = true`, couleurs Rec. 709.
- Seules les images de statut `.complete` sont écrites, avec leur horodatage. La session
  commence à l'horodatage de la première image. ScreenCaptureKit n'envoie rien tant que
  l'écran ne change pas : à l'arrêt, `endSession(atSourceTime:)` reçoit l'heure de l'arrêt
  dans l'horloge hôte, pour que la dernière image dure jusqu'à l'arrêt.
- L'écriture des images se fait sur la file du flux, pas sur le `MainActor`. L'objet qui
  écrit est une classe à part, protégée par sa file : aucune donnée partagée sans garde.
- Une image refusée par l'entrée (`isReadyForMoreMediaData == false`) est sautée. Une
  erreur de `AVAssetWriter` termine l'enregistrement par `onInterrupted`.
- `stop()` arrête le flux, termine le fichier, lit la durée réelle du fichier écrit. Sans
  aucune image écrite, ou si le fichier n'est pas lisible, il supprime le fichier et rend nil.
- `stop()` appelé 2 fois, ou pendant `starting`, ne casse rien : le second appel attend
  le premier ou rend nil.
- Cadre (`RecordingFrameWindow`, dans le même fichier) : fenêtre sans bord, transparente,
  `ignoresMouseEvents = true`, niveau `.statusBar`, sur tous les Spaces. Elle dessine un
  trait rouge de 2 points juste à l'extérieur de la zone. Là où la zone touche le bord de
  l'écran, le trait n'est pas visible : accepté.
- Arrêt automatique à `maximumDuration`, par `onInterrupted`.

### 3.2 Stockage (`Screenshot/CaptureStore.swift`)

```swift
struct CaptureItem {
    // …
    var duration: Double?     // seconds, animations only. Optional: older indexes don't have it.
}

extension CaptureStore {
    /// A free path in Captures/.recording/ for the recorder. Creates the folder (0700).
    func newRecordingURL() -> URL
    /// Moves the finished movie into its capture folder, writes the thumbnail, adds the item.
    /// Removes the movie when it can't be added.
    func add(movie: RecordedMovie) async -> CaptureItem?
}
```

- Disque : `Captures/<uuid>/Enregistrement 2026-12-06 à 15.17.32.mp4` et `thumb.png`,
  mêmes droits que le reste (`0700`, `0600`). `uniqueFileName` prend le préfixe et
  l'extension en paramètres.
- Vignette : une image de l'animé prise à `min(1 s, durée / 2)`, 320 pixels au plus,
  par `AnimationExporter.thumbnail`.
- `Captures/.recording/` est vidé au chargement du store : ce qu'un arrêt brutal laisse
  est illisible. Le rapprochement de l'index ne le prend pas pour une capture (ce n'est
  pas un UUID).
- Dossier orphelin : quand le premier fichier candidat est un `.mp4`, `load()` le met de
  côté sans le classer « unreadable », puis une tâche lit dimensions et durée par les
  API `async` d'`AVURLAsset` (`load(.tracks)`, `load(.duration)`), refait la vignette si
  elle manque et insère l'élément à sa place par date. Illisible : laissé de côté avec
  une ligne de log, comme une image illisible. Pas d'API AVFoundation dépréciée.
- Un animé de l'index dont `duration` est nil (index réécrit par la 0.9.0) est relu de
  la même manière, après le chargement.
- Un animé n'a pas d'annotations : `edits(for:)` rend vide, `setEdits` ne fait rien,
  `exportURL(for:)` rend `fileURL(for:)`, sans lire `edits.json`.
- `prune()` et `delete` ne changent pas. Supprimer un animé en cours de lecture est
  permis : la fenêtre relâche son lecteur (3.4).
- Retour à la 0.9.0 : l'animé apparaît dans la galerie sans aperçu, et sa copie ne
  donne rien d'utilisable. Accepté, rien n'est perdu.

### 3.3 Export (`Screenshot/AnimationExport.swift`, nouveau)

```swift
enum AnimationFormat: String, CaseIterable { case mp4, gif }

struct GIFOptions: Equatable, Sendable {
    /// Fraction of the capture's width in points: 1, 0.66 or 0.5.
    var widthFraction: Double = 1
}

enum AnimationExporter {
    static let gifFrameStep = 0.08              // seconds: 12.5 images per second
    static let gifMaximumDuration = 60.0        // seconds
    static let gifWidthFractions = [1.0, 0.66, 0.5]

    static func gifPixelSize(pixelWidth: Int, pixelHeight: Int, scale: Double, options: GIFOptions) -> CGSize
    /// Encodes a sample of 8 frames spread over the movie and scales to the frame count.
    static func estimateGIFBytes(movie: URL, scale: Double, options: GIFOptions) async throws -> Int64
    /// Writes to a temporary file next to `destination`, then moves it there. Removes it when cancelled.
    static func writeGIF(movie: URL, scale: Double, options: GIFOptions, to destination: URL,
                         progress: @escaping @Sendable (Double) -> Void) async throws
    static func thumbnail(movie: URL, maxPixels: Int) async throws -> Data     // PNG
}
```

- MP4 : l'export est une copie du fichier enregistré, sans nouvel encodage. Son poids
  affiché est le poids exact du fichier.
- GIF : `CGImageDestination` de type GIF, boucle infinie, 1 image toutes les 0,08 s.
  Ce pas tombe juste en centièmes de seconde, l'unité du GIF : la vitesse de lecture est
  exacte. Taille : la taille de la capture en points (pixels / `scale`) multipliée par
  `widthFraction`, arrondie au pixel.
- Les images sont lues dans l'ordre par `AVAssetReader` (ou `AVAssetImageGenerator` à
  tolérance nulle), réduites à la taille du GIF avant d'être données à l'encodeur.
- Poids estimé : l'encodeur de macOS écrit chaque image entière, sans différence d'une
  image à l'autre. Le poids d'un échantillon de 8 images réparties sur la durée, rapporté
  au nombre d'images, donne donc l'estimation. Elle s'affiche avec « ≈ ».
- `Task` annulée : `writeGIF` s'arrête à l'image suivante et retire son fichier temporaire.
- Mémoire : `CGImageDestination` peut garder toutes les images jusqu'à `Finalize`. C'est
  la raison de la limite de 60 secondes. Le réalisateur mesure le pic de mémoire
  (`getrusage`, `ru_maxrss`) d'un export GIF de 60 secondes en pleine largeur et le
  donne dans son retour, sans chercher à le corriger.

### 3.4 Fenêtre (`Screenshot/CaptureWindow.swift`, `Screenshot/CaptureWindowView.swift`, `Screenshot/AnimationPlayer.swift` nouveau)

```swift
// CaptureWindowModel
@Published private(set) var player: AVPlayer?          // non-nil when the single selection is an animation
@Published private(set) var exportProgress: Double?    // a GIF export is running
func togglePlayback()
func cancelExport()

// AnimationPlayer.swift
struct AnimationPlayerView: NSViewRepresentable { let player: AVPlayer }      // AVPlayerView, inline controls
struct AnimationExportOptions: View { /* accessory view of the save panel */ }
@MainActor final class AnimationExportChoice: ObservableObject {
    @Published var format: AnimationFormat
    @Published var gif: GIFOptions
    @Published private(set) var weightText: String      // "1,8 Mo", "≈ 12 Mo", "calcul…"
}
```

- Sélection d'un seul animé : la zone de droite montre le lecteur à la place de la barre
  d'outils et du canevas. `editor.load(nil)`. Le lecteur ne dépasse jamais la taille de
  l'animé en points, et garde ses proportions.
- Lecture : elle démarre seule et tourne en boucle. `AVPlayerView`, `controlsStyle = .inline`,
  `videoGravity = .resizeAspect`. Espace met en pause et relance.
- Le lecteur est relâché (`pause`, `player = nil`) quand la sélection change, quand la
  fenêtre est cachée (`hide()`) ou fermée, et avant la suppression de l'animé. Il est
  recréé par `prepare(selecting:)` à la réouverture.
- Vignette de la galerie : un animé porte en bas à gauche une pastille avec `play.fill`
  et sa durée (`0:12`). La légende ne change pas.
- Barre d'actions, 1 animé : `1280 × 800 px · 0:12 · 1,8 Mo`. Pendant un export GIF :
  « Export GIF… 42 % » et un bouton « Annuler », Enregistrer grisé.
- `⌘C` sur 1 animé : l'URL du fichier MP4 dans le presse-papiers (coller dans Teams ou
  le Finder dépose le fichier), puis fermeture. Plusieurs captures : les URL, comme avant.
- Glisser d'une vignette : le fichier MP4, par `exportURL`, sans changement de code.
- `⌘S` sur 1 animé : `NSSavePanel` avec une vue accessoire.
  - Format : MP4 ou GIF (contrôle segmenté). Le choix règle `allowedContentTypes` et
    l'extension du nom.
  - GIF : largeur « 100 % », « 66 % », « 50 % », avec les pixels obtenus.
  - Ligne « Poids : 1,8 Mo » pour le MP4, « Poids estimé : ≈ 12 Mo » pour le GIF,
    recalculée quand le format ou la largeur change (« calcul… » pendant le calcul, une
    estimation dépassée par un choix plus récent est jetée).
  - Animé de plus de 60 secondes : GIF grisé, avec « GIF limité à 60 secondes ».
  - Le dernier format et la dernière largeur choisis sont gardés dans `Settings`.
  - MP4 : copie. GIF : `writeGIF` en tâche de fond, progression dans la barre d'actions,
    bip et ligne de log en cas d'échec. Jamais d'écrasement silencieux : le panneau
    demande déjà confirmation pour un fichier existant, et c'est le nom confirmé qui
    est écrit.
- `⌘S` sur plusieurs captures : les fichiers tels quels, MP4 pour les animés.
- Clavier (`CaptureWindow.swift:143`), quand la sélection est 1 animé : Espace appelle
  `togglePlayback`. `V`, `R`, `O`, `A`, `T`, `⌫`, `⌦`, `⌘Z`, `⇧⌘Z` sont avalées sans
  effet (l'outil réglé ne change pas). Échap ferme. Le reste ne change pas.
- État vide : une 3e ligne, le raccourci d'enregistrement et « enregistre une zone ».

### 3.5 Module et barre des menus (`Screenshot/ScreenshotModule.swift`, `App/AppDelegate.swift`)

```swift
// ScreenshotModule
func toggleRecording()      // the shortcut: starts (region selection first) or stops
func stopRecording()        // the menu bar icon, the automatic stop
```

- Raccourci `screenshot.record`, enregistré avec les 3 autres tant que le module est actif.
- Départ : `busy` et autorisation comme pour une capture de zone, fenêtre de captures
  cachée, `RegionSelector` avec une taille minimale de 32 × 32 points, puis
  `recorder.start`. Échap ou zone trop petite : rien, la fenêtre revient si elle était
  visible. Une capture d'image (`⇧⌘3`, `⇧⌘4`) pendant un enregistrement est refusée par `busy`.
- Arrêt : `recorder.stop()`, puis `store.add(movie:)`, puis la fenêtre s'ouvre sur l'animé.
  `busy` reste vrai jusqu'à la fin de l'ajout.
- Le raccourci pendant `starting` ou `finishing` est ignoré.
- Module coupé pendant un enregistrement : l'enregistrement est arrêté et gardé, la
  fenêtre ne s'ouvre pas (règle `switchOffs` du lot 1).
- Quitter l'app pendant un enregistrement : l'enregistrement est perdu, son fichier est
  retiré au prochain chargement. Accepté.
- Barre des menus : `AppDelegate` écoute `CaptureRecorder.shared.$state`. Pendant
  `recording`, le bouton montre `stop.circle.fill` en rouge système et le temps écoulé
  (` 0:12`, remis à jour chaque seconde), infobulle « Arrêter l'enregistrement ». Un clic
  appelle `ScreenshotModule.shared.stopRecording()` au lieu d'ouvrir le popover. Hors
  enregistrement, l'icône, le titre (compteur de frappes) et la teinte (anomalies)
  reviennent : une seule fonction `refreshStatusButton()` décide de l'affichage à partir
  des 3 sources.

### 3.6 Réglages (`Core/Settings.swift`, `Core/HotKey.swift`, `UI/Panes/ScreenshotPane.swift`)

- `KeyCombo.defaultScreenshotRecord` : `⇧⌘5` (`kVK_ANSI_5`).
- `screenshotRecordHotKey` (`screenshot.recordHotKey`), `screenshotAnimationFormat`
  (`screenshot.animationFormat`, défaut `mp4`), `screenshotGIFWidth`
  (`screenshot.gifWidth`, défaut `1`, ramené à une des 3 valeurs).
- Page de réglages : une ligne « Enregistrer une zone » entre « Zone » et « Ouvrir la
  galerie », avec l'avertissement macOS existant.

### 3.7 Documentation

`README.md` (tableau des modules et utilisation), `docs/ROADMAP.md` (section 4, lot 3,
et la question ouverte sur la qualité du GIF, qui reste ouverte jusqu'à l'essai).

### 3.8 Précisions après relecture du plan

Elles l'emportent sur les sections 3.1 à 3.6 et sur la section 5 quand elles les
contredisent.

**Enregistrement**
- Images écrites : toute image de statut `.complete` ou `.started` qui porte un
  `CVImageBuffer`. La première image d'un flux peut arriver en `.started`.
- Dernière image : `endSession(atSourceTime:)` seul ne la prolonge pas. L'écrivain garde
  le dernier `CMSampleBuffer` écrit. À l'arrêt, il l'écrit une seconde fois à l'heure de
  l'arrêt dans l'horloge hôte (`CMSampleBufferCreateCopyWithNewTiming`), puis appelle
  `endSession` à cette même heure. Un écran resté fixe 3 secondes donne un fichier de
  3 secondes. Le réalisateur vérifie par la durée lue dans le fichier que les horodatages
  de `SCStream` sont bien dans l'horloge hôte, et le dit dans son retour.
- File : une file série privée, la même pour `sampleHandlerQueue` et pour la fin du
  fichier (`markAsFinished`, `finishWriting`, après `stopCapture`). Jamais
  `DispatchQueue.global`. L'erreur de `stopCapture` sur un flux déjà arrêté est ignorée.
- `stop()` pendant `starting` : il marque l'annulation. `start` la teste après chaque
  `await`, arrête le flux s'il est lancé, supprime le fichier et lève
  `CaptureError.cancelled`. Aucun flux ne survit sans propriétaire. Un second `stop()`
  attend le premier et rend le même résultat ou nil.
- Taille : après l'arrondi au nombre pair, `sourceRect` perd aussi le pixel retiré, pour
  que ScreenCaptureKit ne rééchantillonne pas l'image. Le cadre rouge entoure le rectangle
  final. `scalesToFit` n'est vrai que dans le cas réduit à 3840 × 2160.
- Filtre : le contenu partageable est lu avec `onScreenWindowsOnly: false`, comme
  `CaptureEngine.swift:37`. Si Multitool n'est pas dans la liste des applications, le
  filtre exclut ses fenêtres une à une (`excludingWindows`), avec une ligne de log.
- Signature : `start(screen:region:destination:keeping:)`, où `keeping: [CGWindowID] = []`
  nomme des fenêtres de Multitool à laisser dans l'image (`exceptingWindows`). Seule
  `--record-demo` s'en sert, pour sa mire.
- Débit : `min(max(pixels × 2, 2 000 000), 8 000 000)` bits par seconde, au lieu de la
  règle de 3.1. Un enregistrement de 10 minutes pèse alors 600 Mo au plus, sous la limite
  de 2 Go de la galerie par défaut. `shouldOptimizeForNetworkUse = true`.
- Veille : l'enregistrement s'arrête sur `NSWorkspace.willSleepNotification`, par
  `onInterrupted`. Le temps affiché et la limite de 10 minutes se comptent depuis la date
  de départ.
- Cadre : `collectionBehavior` avec `.canJoinAllSpaces`, `.stationary`, `.fullScreenAuxiliary`.
- « Pas d'API dépréciée » veut dire dépréciée pour la cible macOS 14 : `swift build` ne
  doit donner aucun avertissement nouveau.

**Stockage**
- Un `.mp4` orphelin n'a pas de résolution écrite : son `scale` est celui de l'écran
  principal au moment du rapprochement (`NSScreen.main`, 2 par défaut).
- Rétention : `prune()` ne change pas. Un long animé peut faire partir de vieilles
  captures non épinglées, comme le ferait une série d'images : c'est la règle de place
  maximale choisie dans les réglages.

**Module**
- `⇧⌘5` pendant le sélecteur de zone est ignoré (`busy`). Échap annule la sélection.
- `start` qui lève une erreur autre que `cancelled`, `stop()` ou `add(movie:)` qui rend
  nil : ligne de log, bip, et la fenêtre revient si elle était visible, comme `finish`
  (`ScreenshotModule.swift:110-128`).
- `CombineLatest4` est plein (`ScreenshotModule.swift:27`) : le 4e raccourci a son propre
  abonnement.
- `AnimationFormat` est défini dès la passe A, dans `AnimationExport.swift`.

**Export GIF**
- Règle des images : pour chaque `t = k × 0,08 s` avec `t < durée`, la dernière image de
  la vidéo dont l'horodatage est inférieur ou égal à `t`. Le GIF a donc
  `ceil(durée / 0,08)` images. La vidéo n'a d'images que quand l'écran change : une
  image source peut servir plusieurs fois.
- Lecture par `AVAssetReader`, une seule passe dans l'ordre. Pas d'`AVAssetImageGenerator`
  pour le GIF (il redécode depuis l'image clé à chaque appel). Il reste permis pour la vignette.
- Délai : chaque image porte `kCGImagePropertyGIFDelayTime` et
  `kCGImagePropertyGIFUnclampedDelayTime` à 0,08. La première clé seule est bornée à
  0,1 s à la lecture.
- Fichier temporaire : dans le dossier rendu par
  `FileManager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)`,
  jamais à côté du fichier de l'utilisateur. Mise en place par `replaceItemAt` quand la
  destination existe, par déplacement sinon.
- `⌘S` sur 1 animé écrit le nom confirmé par le panneau, qui a déjà demandé l'accord
  pour remplacer. La règle du nom libre suivi de « 2 » reste pour les images et pour
  l'export de plusieurs captures.
- Un seul export GIF à la fois : `⌘S` pendant un export fait un bip. Fermer la fenêtre
  ne l'annule pas. Quitter l'app l'annule, et son fichier temporaire est retiré.
- `⌘C` sur 1 animé écrit `url as NSURL`, pas l'entrée PNG et TIFF de
  `CaptureWindow.swift:337-344`.

**Fenêtre**
- Boucle : `AVQueuePlayer` et `AVPlayerLooper`, gardés par le modèle (`player` est publié
  comme `AVPlayer`).
- `prepare(selecting:)` (`CaptureWindow.swift:271-279`) teste `kind` : pour un animé,
  `editor.load(nil)` et le lecteur est recréé, car `updatePreview` ne tourne que si la
  sélection change.

**Essai**
- `--record-demo` ouvre d'abord une petite fenêtre de Multitool dans la zone, avec une
  mire animée (un bloc de couleur qui se déplace, redessiné par une minuterie), passée
  dans `keeping`. L'animé a ainsi de vraies images différentes. La mire se ferme à l'arrêt.
- Ordre de la démo : enregistrement, ajout à la galerie, export MP4 puis GIF, lignes de
  log, puis ouverture de la fenêtre sur l'animé. `--snapshot` tombe ainsi après l'export.
- Tolérances : durée du MP4 à 0,5 s de `--record-seconds`. Nombre d'images du GIF égal à
  `ceil(durée du MP4 / 0,08)`, à 1 près. Chaque image du GIF relue par `CGImageSource`
  porte un délai non borné de 0,08.
- Mémoire : mesurée avec `--record-seconds 60`. `ru_maxrss` est en octets sur macOS.
  Au-dessus de 2 Go, le réalisateur le signale comme blocage, sans corriger.
- `index.json` s'écrit 1 seconde après l'ajout, et `kill` ne passe pas par
  `applicationWillTerminate` : attendre 3 secondes avant de le lire.
- L'arrêt automatique à 10 minutes n'est pas mesuré dans ce lot.

## 4. Fichiers et découpage

Le lot touche 13 fichiers : il est réalisé en 2 passes qui se suivent.

| Passe | Fichier | Changement |
|---|---|---|
| A | `Screenshot/CaptureRecorder.swift` | nouveau : flux, écriture du MP4, cadre |
| A | `Screenshot/AnimationExport.swift` | nouveau, limité à `thumbnail` dans cette passe |
| A | `Screenshot/CaptureStore.swift` | `duration`, `.recording/`, `add(movie:)`, rapprochement |
| A | `Screenshot/ScreenshotModule.swift` | raccourci, départ, arrêt |
| A | `Core/Settings.swift`, `Core/HotKey.swift` | réglages et raccourci par défaut |
| A | `UI/Panes/ScreenshotPane.swift` | ligne du raccourci |
| A | `App/AppDelegate.swift` | bouton de la barre des menus, `--record-demo` (enregistrement) |
| B | `Screenshot/AnimationExport.swift` | GIF, estimation |
| B | `Screenshot/AnimationPlayer.swift` | nouveau : lecteur, options d'export |
| B | `Screenshot/CaptureWindow.swift` | lecteur, clavier, copie, export |
| B | `Screenshot/CaptureWindowView.swift` | lecteur, pastille de durée, barre d'actions, état vide |
| B | `App/AppDelegate.swift` | `--record-demo` (export) |
| B | `README.md`, `docs/ROADMAP.md` | documentation |

## 5. Terminé quand

- `swift build` passe sans avertissement nouveau, `./scripts/build-app.sh` produit l'app.
- Aucune frappe ni aucun clic n'est simulé sur le poste : ni `osascript`, ni `CGEvent`,
  ni outil d'automatisation. L'app installée dans `/Applications` n'est ni quittée ni
  modifiée. L'essai lance le binaire construit (`Multitool.app/Contents/MacOS/Multitool`)
  avec des options de développement, et ne tue que ce processus.
- Passe A : `--record-demo <dossier>` enregistre sans sélecteur la zone (100, 100, 640, 400)
  de l'écran principal pendant `--record-seconds <n>` (3 par défaut), l'ajoute à la
  galerie et ouvre la fenêtre dessus. Vérifié : le dossier de la capture contient un
  `.mp4` lisible (dimensions paires, durée proche de n secondes, lues par
  `AVURLAsset` et écrites dans le log) et `thumb.png`, `index.json` porte `kind`
  `animation` et `duration`, `Captures/.recording/` est vide.
- Passe B : la même option exporte ensuite l'animé dans `<dossier>` en MP4 et en GIF
  pleine largeur, et écrit dans le log le poids estimé du GIF, son poids réel et le pic
  de mémoire. Vérifié : les 2 fichiers existent, le GIF a le bon nombre d'images et la
  bonne taille (lus par `CGImageSource`), l'estimation est à moins de 25 % du poids réel.
  `--snapshot` montre le lecteur et la barre d'actions avec la durée.
- Si l'autorisation Enregistrement de l'écran manque au binaire construit, le dire dans
  le retour sans la contourner.
- Les captures créées pour l'essai sont supprimées ensuite. Aucune capture de Maxime
  n'est touchée.

## 6. À essayer à l'écran par Maxime

- `⇧⌘5` libéré dans Réglages Système, puis `⇧⌘5`, une zone, une action à l'écran,
  `⇧⌘5` : la fenêtre s'ouvre sur l'animé, qui tourne en boucle.
- Arrêt par l'icône rouge de la barre des menus, temps écoulé à côté.
- Le cadre rouge entoure la zone et n'apparaît pas dans l'animé.
- `⌘S`, MP4 puis GIF aux 3 largeurs : le poids annoncé et le poids du fichier.
- Qualité du GIF sur un vrai enregistrement (question ouverte de la feuille de route).
- `⌘C` puis `⌘V` dans Teams : le MP4 arrive en pièce jointe.
- Glisser un animé vers le Finder.
- Espace met en pause, supprimer un animé en cours de lecture.

## 7. Mineurs notés, sans correction

Relevés par les 2 relectures indépendantes (enregistrement, puis lecture et export).

- La première image peut être sautée si l'écrivain n'est pas prêt : le début du fichier
  est alors vide jusqu'à l'image suivante.
- Dans le cas réduit à 3840 × 2160, l'arrondi au nombre pair peut laisser une bande noire
  d'1 pixel.
- `add(movie:)` qui échoue sur le déplacement laisse un dossier avec `thumb.png` seul,
  retiré au chargement suivant.
- Un second processus Multitool (binaire de développement lancé pendant que l'app
  installée enregistre) vide le `.recording/` partagé. Possible en développement seulement.
- `--record-demo` passe hors du module : le clic sur l'icône n'arrête pas la démo.
- La progression de l'export GIF affiche 100 % avant la phase la plus lourde
  (`CGImageDestinationFinalize`), et « Annuler » n'agit qu'à la fin de cette phase.
- Le panneau calcule le budget avec les valeurs de l'index, `writeGIF` avec celles du
  fichier : une largeur proposée peut être refusée à l'écriture, par un bip.
- Durée inconnue : le GIF est grisé avec le message « trop long ou trop grand ».
- Les images vidéo (Rec. 709) sont lues comme du sRGB : léger écart de couleur dans le GIF.
- Pendant un export GIF, `⌘S` sur une image fait un bip.
- Les courses à la coupure du module pendant le départ, une panne d'écriture pendant le
  départ et l'arrêt automatique à 10 minutes sont corrigés ou écrits, mais pas essayés :
  il faudrait provoquer la course ou la panne.

## 8. Mesures et décisions prises pendant la réalisation

- **Estimation du GIF.** L'encodeur de macOS n'écrit pas chaque image entière : il n'écrit
  que ce qui change d'une image à l'autre. La règle de 3.3 (8 images espacées) donnait
  68 % d'écart. L'estimation encode 3 suites de 48 images consécutives, ou tout le GIF
  s'il a 144 images au plus. Mesuré : 0 % d'écart sur 3 secondes, 3,6 % sur 60 secondes.
- **Mémoire de l'export GIF.** Mesuré sur 60 secondes en 640 × 400 : 2,34 Go de pic,
  pendant `CGImageDestinationFinalize`, soit environ 11 octets par pixel et par image.
  L'encodeur de macOS garde tout le GIF en mémoire avant de l'écrire. La limite de
  60 secondes ne suffit pas : une zone de 1280 × 800 demanderait 8 Go.
- **Budget du GIF.** `AnimationExporter.gifPixelBudget = 90 000 000` : un GIF est permis
  quand `largeur × hauteur × nombre d'images` reste sous ce budget, soit 1 Go de pic
  environ. Dans le panneau, une largeur hors budget est grisée. Quand aucune largeur ne
  tient, le GIF est grisé avec « Animé trop long ou trop grand pour un GIF ». La limite
  de 60 secondes reste. Si la largeur gardée dans les réglages est hors budget, le
  panneau prend la plus grande largeur permise. `writeGIF` refuse aussi un export hors
  budget, par une erreur.
- Écrire le GIF par morceaux pour lever ce budget est une question ouverte, à arbitrer.
