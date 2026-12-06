# Brief : Captures d'écran, lot 2 (annotations)

Branche `screenshot-annotations`, créée depuis `main` (0.8.0, `784cda9`). Cible : macOS 27.2,
minimum macOS 14. Demande de Maxime du 6 décembre 2026 : annoter une capture dans la
fenêtre, avec rectangle, flèche, cercle et texte, puis `⌘C` pour la copier et fermer.

Le lot 1 (`docs/screenshot-lot1-brief.md`) a posé la capture, le stockage et la fenêtre.
Ce lot transforme l'aperçu de droite en éditeur.

## 1. Ce que l'existant impose

| Constat (code de la 0.8.0) | Conséquence |
|---|---|
| `CaptureStore.fileURL(for:)` rend l'original, et sert à la copie, au glisser et à `⌘S` (`CaptureWindow.swift:245-306`, `CaptureWindowView.swift:65`). | Une capture annotée a besoin d'un fichier aplati : c'est lui que la copie, le glisser et `⌘S` donnent. L'original n'est jamais modifié. |
| Le rapprochement de l'index (`CaptureStore.swift:310-330`) prend pour fichier principal le premier `.png` par nom qui n'est ni `thumb.png` ni `edits.json`. | Le fichier aplati ne doit pas pouvoir être pris pour l'original : il vit dans un sous-dossier. |
| L'aperçu (`PreviewImageView`, `CaptureWindowView.swift:452-498`) est une `NSImageView` qui lance le glisser du fichier. | Elle est remplacée par un canevas. Le glisser du fichier depuis l'aperçu ne reste possible qu'avec l'outil Pointeur, sur une zone sans forme. Le glisser depuis une vignette ne change pas. |
| Le routeur clavier (`CaptureWindow.swift:94-116`) prend `⌘C`, `⌘S`, `⌘P`, `⌘A`, `⌘W`, `⌘⌫`, Échap et les flèches. | Il gagne les touches de l'éditeur (3.5) et doit laisser passer toutes les touches pendant la saisie d'un texte. |
| `byteSize` d'une capture compte son dossier entier. | Il est recalculé quand le fichier aplati est écrit ou retiré. |

## 2. Périmètre

Dans le lot : 4 formes (rectangle, ellipse, flèche, texte), 6 couleurs, 3 épaisseurs,
sélection, déplacement, redimensionnement et suppression d'une forme, annuler et
rétablir, retouches gardées avec la capture et modifiables plus tard, copie, glisser
et `⌘S` de l'image annotée, vignette à jour.

Hors du lot : floutage, recadrage, surlignage, numéros, dessin à main levée, rotation,
choix de police, sélection de plusieurs formes, annotations sur plusieurs captures à la
fois, animé (lots 3 et 4).

## 3. Conception

Interface en français, code et commentaires en anglais. L'interface (barre d'outils,
boutons) passe par `Orbe`. Les 6 couleurs d'annotation sont du contenu, pas de
l'interface : elles sont définies une fois dans `AnnotationPalette`, hors d'Orbe.
Aucune dépendance nouvelle.

### 3.1 Modèle (`Screenshot/Annotation.swift`)

```swift
struct Annotation: Codable, Identifiable, Equatable {
    enum Shape: String, Codable { case rectangle, ellipse, arrow, text }
    let id: UUID
    var shape: Shape
    /// Image points (pixels / scale), origin top-left.
    /// rectangle, ellipse: two opposite corners. arrow: tail then head. text: start = top-left, end unused.
    var start: CGPoint
    var end: CGPoint
    var color: String        // AnnotationPalette key
    var weight: Int          // 1, 2 or 3
    var text: String?
}

struct CaptureEdits: Codable, Equatable {
    var version = 1
    var annotations: [Annotation] = []   // drawing order, last on top
}

enum AnnotationPalette {
    static let keys = ["red", "yellow", "green", "blue", "white", "black"]
    static func color(_ key: String) -> NSColor     // unknown key = red
    static func lineWidth(_ weight: Int) -> CGFloat  // points: 3, 5, 8
    static func fontSize(_ weight: Int) -> CGFloat   // points: 16, 24, 36
}

enum AnnotationRenderer {
    /// Draws in a context whose user space is image points, origin top-left.
    /// The same code draws the canvas and the flattened file.
    static func draw(_ annotations: [Annotation], in context: CGContext)
    static func bounds(of annotation: Annotation) -> CGRect     // for hit tests and handles
    /// Original pixels with the annotations on top.
    static func flatten(_ image: CGImage, scale: Double, edits: CaptureEdits) -> CGImage?
}
```

- Coordonnées en points de l'image, pour qu'une forme garde sa taille apparente sur
  une capture Retina. L'aplatissement multiplie par `scale`.
- Rectangle et ellipse : contour seul, jonctions arrondies. Flèche : trait à bout rond
  et pointe pleine, pointe proportionnelle à l'épaisseur. Texte : police système
  demi-grasse, sur une ligne ou plusieurs (retours à la ligne saisis), sans fond.
- Une forme dont `shape` ou `color` est inconnu d'une version future est gardée dans
  le fichier et ignorée au dessin : décoder forme par forme, comme l'index au lot 1.

### 3.2 Stockage (`Screenshot/CaptureStore.swift`)

```swift
extension CaptureStore {
    func edits(for item: CaptureItem) -> CaptureEdits          // empty when no edits.json
    /// Writes edits.json now, then flattens and refreshes the thumbnail off the main thread.
    func setEdits(_ edits: CaptureEdits, for item: CaptureItem)
    /// Waits for the pending flatten of this capture, if any.
    func flush(_ item: CaptureItem) async
    /// The file to copy, drag or export: the flattened file when the capture has annotations, else the original.
    func exportURL(for item: CaptureItem) -> URL
}
```

- Disque : `Captures/<uuid>/edits.json` et `Captures/<uuid>/rendered/<fileName>`. Le
  sous-dossier garde au fichier aplati le nom de la capture, pour le glisser. Mêmes
  droits que le reste (`0700`, `0600`).
- `setEdits` avec une liste vide retire `edits.json` et `rendered/` : la capture
  redevient l'original, et `thumb.png` est refait depuis lui.
- L'aplatissement est regroupé : plusieurs `setEdits` rapprochés (0,3 s) ne donnent
  qu'un rendu, et un rendu dépassé par une retouche plus récente est jeté. Écriture
  atomique : un glisser ne voit jamais un fichier à moitié écrit.
- `fileURL(for:)` continue de rendre l'original. `byteSize` est recalculé après chaque
  rendu, puis `objectWillChange` prévient la fenêtre (vignette, poids).
- Le rapprochement de l'index ignore le sous-dossier `rendered/` et `edits.json`. Un
  dossier `rendered/` sans `edits.json` est retiré au chargement.
- `prune()` et `delete` ne changent pas : ils retirent le dossier entier.

### 3.3 Canevas (`Screenshot/AnnotationCanvas.swift`)

Une `NSView` (`AnnotationCanvasView`) hébergée par `NSViewRepresentable`, qui remplace
`CapturePreview`. Elle dessine l'image ajustée à la place disponible, jamais agrandie
au-delà de sa taille réelle, puis les annotations par `AnnotationRenderer.draw` avec
la transformation points de l'image vers points de la vue.

```swift
enum AnnotationTool: String, CaseIterable { case pointer, rectangle, ellipse, arrow, text }

@MainActor
final class AnnotationEditor: ObservableObject {
    @Published var tool: AnnotationTool           // remembered in Settings
    @Published var color: String                  // remembered in Settings
    @Published var weight: Int                    // remembered in Settings
    @Published private(set) var annotations: [Annotation]
    @Published var selectedID: UUID?
    @Published private(set) var isEditingText: Bool
    var canUndo: Bool { get }
    var canRedo: Bool { get }
    func load(_ item: CaptureItem?)               // nil = no single selection
    func undo()
    func redo()
    func deleteSelected()
    func clearAll()                               // back to the original, undoable
}
```

- Outil de forme : glisser crée la forme. Une forme de moins de 4 points est
  abandonnée. L'outil reste actif après la création, et la forme créée est
  sélectionnée.
- Outil Texte : un clic pose un champ de saisie à cet endroit, dans la couleur et la
  taille courantes. `↩` valide, `⇧↩` va à la ligne, Échap annule, un clic ailleurs
  valide. Un texte vide n'est pas gardé.
- Outil Pointeur : un clic sur une forme la sélectionne, un glisser la déplace, ses
  poignées la redimensionnent (4 coins pour rectangle et ellipse, 2 bouts pour la
  flèche, aucune pour le texte). Un double clic sur un texte rouvre sa saisie. Un clic
  dans le vide désélectionne. Un glisser parti du vide lance le glisser du fichier,
  comme au lot 1 (`NSDraggingSource`, masque `.copy`), après `flush`.
- Avec un outil de forme, un clic sur une forme existante ne la sélectionne pas : il
  commence une nouvelle forme.
- Changer la couleur ou l'épaisseur quand une forme est sélectionnée la modifie, et
  devient aussi le réglage courant.
- Les formes restent dans l'image : un déplacement ou un redimensionnement est borné
  aux limites de l'image.
- Chaque geste terminé (création, déplacement, redimensionnement, changement de
  couleur, suppression, texte validé) est 1 pas d'annulation et 1 appel à `setEdits`.
  Un glisser en cours n'écrit rien.
- L'historique d'annulation est en mémoire, par capture, et repart de zéro quand on
  change de capture ou qu'on ferme la fenêtre.
- Changer de capture pendant une saisie de texte valide le texte d'abord.

### 3.4 Barre d'outils (`Screenshot/CaptureWindowView.swift`)

Au-dessus du canevas, visible quand 1 seule capture est sélectionnée :

- les 5 outils, en icônes SF Symbols avec leur touche en infobulle : Pointeur `V`,
  Rectangle `R`, Ellipse `O`, Flèche `A`, Texte `T`,
- les 6 pastilles de couleur,
- les 3 épaisseurs,
- Annuler et Rétablir,
- « Revenir à l'original », grisé sans annotation.

La barre ne doit pas passer sous les boutons de la fenêtre (`Layout.titleBar`).
Les réglages `screenshot.tool`, `screenshot.annotationColor`, `screenshot.annotationWeight`
(défauts : `arrow`, `red`, `2`) s'ajoutent à `Core/Settings.swift`.

L'outil par défaut est la flèche : le geste attendu après une capture est d'annoter.
Le glisser du fichier reste possible depuis la vignette avec tous les outils.

### 3.5 Clavier (`Screenshot/CaptureWindow.swift`)

Pendant la saisie d'un texte, le routeur laisse passer toutes les touches : le champ
gère `↩`, `⇧↩` et Échap lui-même, et `⌘C`, `⌘V`, `⌘A`, `⌘Z` agissent sur le texte.

Hors saisie, s'ajoutent aux touches du lot 1 :

| Touche | Effet |
|---|---|
| `V`, `R`, `O`, `A`, `T` sans modificateur | choisit l'outil |
| `⌫` ou `⌦` sans modificateur | supprime la forme sélectionnée |
| `⌘Z`, `⇧⌘Z` | annule, rétablit |
| Échap | désélectionne la forme s'il y en a une, sinon ferme la fenêtre |

`⌘⌫` supprime toujours la capture. `↑` `↓` naviguent toujours dans l'historique.
`⌘C` attend `flush` puis copie l'image annotée et ferme. `⌘S` et le glisser attendent
`flush` aussi.

### 3.6 Copie et export (`Screenshot/CaptureWindow.swift`)

`copySelectionAndClose`, `saveSelection`, `export` et le glisser des vignettes passent
de `fileURL(for:)` à `exportURL(for:)`, après `flush` des captures concernées. Les
règles du lot 1 restent : PNG, TIFF et URL pour 1 image, URL pour plusieurs, jamais
d'écrasement.

### 3.7 Documentation

`README.md` (utilisation : outils et touches) et `docs/ROADMAP.md` (section 4, lot 2).

### 3.8 Précisions après relecture du plan

Elles l'emportent sur les sections 3.1 à 3.6 quand elles les contredisent.

**Rendu et fichier aplati**
- `exportURL(for:)` est synchrone et ne rend jamais un fichier absent ou dépassé. Si
  la capture a des annotations et que `rendered/<fileName>` manque ou est plus ancien
  que `edits.json`, le rendu se fait tout de suite, sur place, avant de rendre l'URL.
  C'est ce qui sert au glisser (`pasteboardWriterForItemAt` et `mouseDragged` sont
  synchrones) et après un arrêt pendant les 0,3 s d'attente. Si le rendu échoue,
  `exportURL` rend l'original, avec une ligne de log.
- Le rendu différé en arrière-plan reste, pour que ce cas synchrone soit rare. `flush`
  attend ce rendu.
- Un rendu n'écrit que si le dossier de la capture existe encore, sans jamais le
  recréer, et vérifie à son retour que la capture est toujours dans `items`. `delete`
  et `prune` annulent le rendu en attente.
- `folderSize` (`CaptureStore.swift:162-168`) compte aussi les sous-dossiers.
- `rendered` s'ajoute à `sideFiles` (`CaptureStore.swift:47`), et le fichier principal
  n'est jamais cherché dans un sous-dossier.
- Après un rendu, le store remplace l'élément dans `items` (nouveau `byteSize`), et
  `CaptureWindowModel` retire la vignette de son cache `thumbnails`
  (`CaptureWindow.swift:135, 186-192`) : il écoute `store.$items`, pas `objectWillChange`.
- Retour à la 0.8.0 : rien ne casse, mais la copie donne l'original alors que la
  vignette montre les formes. Accepté.

**Modèle**
- `CaptureEdits` garde à leur place dans l'ordre de dessin les formes qu'il ne sait
  pas décoder (forme inconnue, version future) et les réécrit telles quelles. Elles ne
  sont ni dessinées ni sélectionnables.
- Une couleur inconnue se dessine en rouge. Un `weight` hors de 1 à 3 est borné.
- `CGPoint` s'écrit sous sa forme `Codable` d'origine, un tableau `[x, y]`.

**Canevas et texte**
- `AnnotationCanvasView` a `isFlipped = true`. L'aplatissement retourne le repère du
  `CGContext` et dessine le texte sous `NSGraphicsContext(cgContext:flipped: true)`,
  sinon le texte sort à l'envers dans le fichier.
- Le champ de saisie est une `NSTextView` (`allowsUndo = true`,
  `lineFragmentPadding = 0`, `textContainerInset = .zero`, pas de retour à la ligne
  automatique), avec une police de `fontSize × échelle de la vue`. Le texte validé ne
  doit pas se décaler par rapport au champ.
- Test de clic : une forme est touchée quand la distance au trait est inférieure ou
  égale à `max(lineWidth / 2, 6 points d'écran)`. Le texte se touche sur tout son cadre.
  Le clic dans un rectangle vide ne le sélectionne pas.
- Le seuil d'abandon d'une forme est de 4 points d'écran.
- Pendant le décodage de l'image, la vignette qui la remplace porte déjà les formes :
  ne pas les dessiner par-dessus tant que l'image réelle n'est pas là.
- Un changement de couleur ou d'épaisseur pendant une saisie s'applique au texte en
  cours. Un texte déplacé reste tout entier dans l'image.
- `AnnotationEditor` appartient à `CaptureWindowModel` (`model.editor`). Son
  historique d'annulation survit à `hide()` (capture en série), et repart de zéro à la
  fermeture ou au changement de capture.

**Clavier et actions**
- Le test « saisie en cours » passe avant tout le reste dans `handle`
  (`CaptureWindow.swift:94`), donc avant Échap.
- Toute action valide d'abord la saisie en cours : `⌘C`, `⌘S`, `⌘P`, `⌘⌫`, les boutons
  de la barre d'actions, la fermeture, un changement d'outil.
- `V`, `R`, `O`, `A`, `T` : sans `⌘`, `⌃` ni `⌥`. Maj et Verrouillage majuscules ne
  comptent pas.
- « Revenir à l'original » est aussi 1 pas d'annulation.

**Essai**
- `--annotate-demo` ne touche à aucune capture existante : elle crée sa propre
  capture par `add(image:scale:)` à partir d'une image unie fabriquée en mémoire,
  l'annote, et ouvre la fenêtre dessus. Le réalisateur supprime cette capture après
  l'essai.

## 4. Fichiers

| Fichier | Changement |
|---|---|
| `Screenshot/Annotation.swift` | nouveau : modèle, palette, rendu |
| `Screenshot/AnnotationCanvas.swift` | nouveau : éditeur, canevas, saisie de texte |
| `Screenshot/CaptureStore.swift` | retouches, aplatissement, rapprochement |
| `Screenshot/CaptureWindow.swift` | clavier, copie et export, liaison de l'éditeur à la sélection |
| `Screenshot/CaptureWindowView.swift` | barre d'outils, canevas à la place de l'aperçu |
| `Core/Settings.swift` | 3 réglages |
| `README.md`, `docs/ROADMAP.md` | documentation |

## 5. Terminé quand

- `swift build` passe sans avertissement nouveau, `./scripts/build-app.sh` produit l'app.
- Une option de développement `--annotate-demo` ajoute à la capture la plus récente
  une forme de chaque type par `setEdits`, puis ouvre la fenêtre dessus. Elle sert à
  vérifier sans souris : `--snapshot` montre les 4 formes dans le canevas, le fichier
  `rendered/<fileName>` existe aux dimensions de l'original, et `thumb.png` montre les
  formes. Elle ne s'exécute que sur une copie de capture créée pour l'essai, à
  supprimer ensuite : jamais sur une capture de Maxime.
- Une capture sans annotation n'a ni `edits.json` ni `rendered/`.

## 6. À essayer à l'écran par Maxime

- Capture, flèche, `⌘C`, `⌘V` dans Teams : l'image collée porte la flèche.
- Les 4 formes, les 6 couleurs, les 3 épaisseurs.
- Déplacer, redimensionner, supprimer une forme. `⌘Z` et `⇧⌘Z`.
- Rouvrir une capture annotée la veille et modifier une forme.
- Texte avec accents et retour à la ligne.
- « Revenir à l'original ».
- Glisser une capture annotée vers le Finder.

## 7. Mineurs notés, sans correction

- La fenêtre voit qu'une capture a été rendue de nouveau parce que son `byteSize` change.
  Si 2 rendus successifs pèsent exactement le même nombre d'octets, la vignette en cache
  reste l'ancienne jusqu'au rendu suivant.
- Quitter l'app écrit le rendu en attente, et « Revenir à l'original » refait la vignette
  tout de suite. Seul un arrêt brutal (plantage, `kill -9`) pendant les 0,3 s d'attente
  laisse `thumb.png` sans la dernière retouche. Le prochain `exportURL` (copie, glisser,
  export) refait alors le rendu et la vignette.
