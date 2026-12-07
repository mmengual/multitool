# Brief : Captures d'écran, lot 4 (montage d'un animé)

Branche `screenshot-lot4`, créée depuis `main` (0.10.0, `f6ca816`). Cible : macOS 27.2,
minimum macOS 14. Décisions de Maxime du 7 décembre 2026 : les coupes portent sur le
début, la fin et des passages au milieu (n° 1421), et le budget du GIF reste, calculé sur
l'animé monté (n° 1422, qui remplace la n° 1382).

Le lot 3 (`docs/screenshot-lot3-brief.md`) a posé l'enregistrement en MP4, la lecture en
boucle et l'export MP4 ou GIF. Ce lot ajoute le montage : coupes, vitesse, images par
seconde du GIF.

## 1. Ce que l'existant impose

- L'animé est un MP4 H.264 sans son, à 30 images par seconde au plus. Les images n'arrivent
  que quand l'écran change : l'écart entre 2 images est variable.
- L'original n'est jamais modifié (décision du lot 2). Une image annotée garde ses
  retouches dans `edits.json` et son fichier aplati dans `rendered/`, écrit en tâche de
  fond puis attendu par `flush(_:)` avant un export.
- `⌘C` et le glisser passent par `CaptureStore.exportURL(for:)`. L'export d'un animé copie
  `fileURL(for:)` (`CaptureWindow.swift`, `saveAnimation`).
- Le GIF est limité à 60 secondes et à `gifPixelBudget` (90 000 000 de
  `largeur × hauteur × images`).
- Pas de cible de tests dans `Package.swift` : la vérification passe par des options de
  développement du binaire, comme `--record-demo`.

## 2. Périmètre

Dans le lot :
- rogner le début et la fin, retirer des passages au milieu, les rétablir,
- une vitesse pour tout l'animé : 0,5×, 1×, 1,5×, 2×, 4×,
- images par seconde du GIF au choix à l'export : 25, 12,5, 10 ou 5,
- lecture de l'animé monté, durée montée dans la galerie, annuler et rétablir,
- export MP4, `⌘C` et glisser de l'animé monté.

Hors du lot : vitesse par passage, images par seconde du MP4, recadrage, annotations sur
un animé, son, encodeur GIF maison.

## 3. Conception

### 3.1 Modèle (`Screenshot/AnimationMontage.swift`, nouveau)

```swift
/// The montage of one animation, as stored in montage.json. Times in seconds of the recorded movie.
struct AnimationMontage: Codable, Equatable, Sendable {
    struct Cut: Codable, Equatable, Sendable { var from: Double; var to: Double }
    var version = 1
    var start: Double = 0          // trimmed beginning
    var end: Double? = nil         // trimmed end, nil: the movie's end
    var cuts: [Cut] = []           // removed passages, inside start...end
    var speed: Double = 1          // one of `speeds`

    static let speeds = [0.5, 1, 1.5, 2, 4]
    static let minimumKept = 0.2   // seconds of movie kept at least
    static let minimumCut = 0.1    // a shorter cut is dropped

    /// Nothing changed: the animation is its recorded movie.
    var isEmpty: Bool
    /// Clamped to 0...duration, cuts sorted, merged, clipped to start...end, short ones dropped,
    /// a cut touching start or end folded into it, speed snapped to `speeds`.
    /// A montage that would keep less than `minimumKept` is returned unchanged from `self`'s
    /// previous valid form by the caller: `normalized` returns nil in that case.
    func normalized(duration: Double) -> AnimationMontage?
    func timeline(duration: Double) -> MontageTimeline
}

/// The pure mapping between the recorded movie's time and the edited animation's time.
struct MontageTimeline: Equatable, Sendable {
    let kept: [ClosedRange<Double>]      // movie time, sorted, never empty
    let speed: Double
    /// Seconds of the edited animation: kept seconds / speed.
    var duration: Double
    /// The edited time at which the movie frame stamped `time` shows. A frame inside a cut
    /// or before the start maps to the edited time of the next kept range's start: it is
    /// the frame on screen there until a newer one comes. nil after the last kept range.
    func editedTime(ofMovieTime time: Double) -> Double?
    /// The movie time shown at this edited time, clamped to the animation.
    func movieTime(ofEditedTime time: Double) -> Double
    /// The kept ranges as an AVFoundation composition: one video track, speed applied.
    func composition(of asset: AVAsset) async throws -> AVMutableComposition
}
```

`composition(of:)` insère chaque plage gardée de la piste vidéo, dans l'ordre, puis
applique la vitesse par `scaleTimeRange` sur toute la durée. Elle sert au lecteur et au
rendu MP4. Le GIF n'en dépend pas : il lit le film enregistré et place chaque image par
`editedTime(ofMovieTime:)`, pour ne dépendre d'aucun comportement d'AVFoundation sur les
plages étirées.

### 3.2 Stockage (`Screenshot/CaptureStore.swift`)

- `montage.json` dans le dossier de la capture, à côté du MP4, écrit de façon atomique,
  droits `0600`. Fichier à part de `edits.json` : la lecture des annotations reste
  intacte. Ajouté à `sideFiles`. Un montage vide retire `montage.json` et `rendered/`.
- `CaptureItem.editedDuration: Double?` : la durée montée, `nil` sans montage. Optionnel,
  comme `duration`, pour les index plus anciens. La galerie et le panneau affichent
  `editedDuration ?? duration`.

```swift
extension CaptureStore {
    func montage(for item: CaptureItem) -> AnimationMontage          // empty when none or unreadable
    /// Normalizes, writes montage.json, updates editedDuration and the thumbnail (frame at the
    /// montage's start), drops the outdated rendered movie and schedules a new render.
    func setMontage(_ montage: AnimationMontage, for item: CaptureItem)
}
```

- Rendu : comme une image annotée, l'animé monté est écrit dans `rendered/<fileName>` en
  tâche de fond, 1,5 seconde après le dernier changement, annulé par un changement plus
  récent. Le rendu écrit dans un fichier temporaire du même dossier puis le déplace.
  `rendered/` ne compte comme à jour que si `rendered/montage.json` (copie du montage
  rendu) est égal au montage courant. Au chargement, un rendu absent ou périmé d'un animé
  monté est relancé.
- `exportURL(for:)` d'un animé : le fichier rendu s'il est à jour, sinon l'original pour un
  animé sans montage. Pour un animé monté dont le rendu n'est pas prêt, les appelants
  attendent `flush(_:)` (déjà en place pour les images). `renderIsPending(_:)` le dit.
- `byteSize` compte le rendu, donc la rétention aussi.

### 3.3 Export (`Screenshot/AnimationExport.swift`)

```swift
struct GIFOptions: Equatable, Sendable {
    var widthFraction: Double = 1
    var frameStep: Double = 0.08          // one of gifFrameSteps
}
extension AnimationExporter {
    static let gifFrameSteps = [0.04, 0.08, 0.10, 0.20]     // 25, 12.5, 10, 5 images per second
    /// Renders the edited movie: H.264, no sound, 30 images per second at most.
    static func writeMovie(movie: URL, montage: AnimationMontage, to destination: URL,
                           progress: @escaping @Sendable (Double) -> Void) async throws
}
```

- `gifFrameCount`, `gifDurationAllowed`, `gifFitsBudget`, `estimateGIFBytes` et `writeGIF`
  reçoivent le montage (ou sa `MontageTimeline`) et le pas. La limite de 60 secondes et
  le budget portent sur la durée montée et sur le nombre d'images du GIF réellement écrit.
- `gifImages` : l'image k montre la dernière image du film dont le temps monté est
  inférieur ou égal à `k × frameStep`. Une image tombée dans une coupe remplace la
  précédente au temps monté du début de la plage suivante. La lecture s'arrête après la
  dernière plage gardée. Pour un échantillon de l'estimation, `reader.timeRange` va de
  `movieTime(ofEditedTime:)` du début à celui de la fin de l'échantillon.
- Les 4 pas tombent juste en centièmes de seconde : la vitesse du GIF reste exacte.
- `writeMovie` : `AVAssetExportSession` sur la composition, préréglage
  `AVAssetExportPresetHighestQuality`, avec une `AVMutableVideoComposition` à 1/30 s quand
  la vitesse dépasse 1. Le réalisateur mesure le débit du rendu d'un montage sans coupe à
  vitesse 1 face à l'original. S'il dépasse 2 fois celui de l'original, il passe à
  `AVAssetReader` et `AVAssetWriter` avec la règle de débit de l'enregistreur
  (`CaptureRecorder.swift:370`) et le dit dans son retour.
- Export MP4 : copie du fichier rendu après `flush`, comme aujourd'hui pour l'original.
  Le poids affiché est exact quand le rendu est prêt, « calcul… » sinon.

### 3.4 Panneau d'export (`Screenshot/AnimationPlayer.swift`, `Core/Settings.swift`)

- `AnimationExportChoice` reçoit le montage. Une ligne « Images par seconde » sous
  « Largeur » : 25, 12,5, 10, 5, active pour le GIF seulement.
- Une combinaison largeur et images par seconde hors budget est grisée. Quand le choix
  gardé ne tient pas, le panneau prend la plus grande largeur qui tient au pas gardé,
  sinon le pas le plus fin qui laisse tenir une largeur. Les notes existantes restent.
- `Settings.screenshotGIFFrameStep`, 0,08 par défaut, clé `screenshot.gifFrameStep`,
  ramené à la valeur permise la plus proche à la lecture.
- Les estimations sont gardées par couple (largeur, pas).

### 3.5 Éditeur et lecteur (`Screenshot/MontageEditor.swift` nouveau, `Screenshot/CaptureWindow.swift`)

```swift
@MainActor
final class MontageEditor: ObservableObject {
    @Published private(set) var montage = AnimationMontage()
    @Published var selection: ClosedRange<Double>?        // movie time, drawn in the band
    @Published private(set) var canUndo: Bool
    @Published private(set) var canRedo: Bool
    func load(_ item: CaptureItem?)                       // nil: no animation selected
    func setStart(_ time: Double, final: Bool)            // handle drag: final commits and saves
    func setEnd(_ time: Double, final: Bool)
    func removeSelection()                                // adds a cut
    func restoreCut(at time: Double)                      // removes the cut holding this time
    func setSpeed(_ speed: Double)
    func reset()
    func undo(); func redo()
}
```

- Chaque changement validé passe par `CaptureStore.setMontage` et entre dans la pile
  d'annulation, bornée à 50. La pile repart de zéro à chaque animé chargé.
- Le lecteur joue `timeline.composition(of:)` par `AVPlayerLooper`. Un montage validé
  recharge l'élément du lecteur et reprend la lecture au temps monté du point modifié.
  Pendant le glisser d'une poignée, le lecteur est en pause sur l'image du film à ce temps.
- Clavier, 1 animé sélectionné : `⌘Z` et `⇧⌘Z` annulent et rétablissent le montage, `⌫`
  retire le passage sélectionné (sans sélection, sans effet), Espace reste lecture et pause.
- `⌘C` et `⌘S` d'un animé monté attendent le rendu (`flush`), la barre de progression
  existante affichée. Le glisser d'un animé dont le rendu n'est pas prêt est refusé.

### 3.6 Bande de montage (`Screenshot/MontageBand.swift` nouveau, `Screenshot/CaptureWindowView.swift`)

Sous le lecteur, sur sa largeur, 56 points de haut, au design system Orbe :
- une suite de vignettes du film enregistré (`AVAssetImageGenerator`, une par 80 points
  de large environ), sur toute sa durée : la bande est en temps du film, coupes comprises,
- les parties retirées (avant le début, après la fin, coupes) assombries et hachurées,
- 2 poignées aux bornes début et fin, glissables,
- un glisser dans la bande pose `selection`, un clic place la tête de lecture,
- la tête de lecture, placée par `movieTime(ofEditedTime:)` du temps du lecteur.

Sous la bande, une ligne : « Retirer le passage » (actif avec une sélection), « Rétablir
le passage » (actif quand la tête de lecture ou le clic est dans une coupe), le menu de
vitesse, « Réinitialiser » (actif quand le montage n'est pas vide), et la durée « 0:12
sur 0:20 » (montée sur enregistrée). Chaque contrôle a son libellé VoiceOver.

### 3.7 Options de développement (`App/AppDelegate.swift`)

`--montage-demo <dossier>` : enregistre comme `--record-demo` (mêmes `--record-seconds`),
puis pose le montage début 0,5 s, fin durée − 0,5 s, une coupe de 1 s au milieu, vitesse 2,
attend le rendu, exporte dans `<dossier>` le MP4 monté et le GIF à 10 images par seconde,
et écrit dans le log les valeurs vérifiées ci-dessous. Elle lance d'abord un contrôle de
`MontageTimeline` sur des cas fixes (sans coupe, coupe au milieu, coupes qui se
chevauchent, vitesse 0,5 et 4, image dans une coupe, montage trop court refusé) et écrit
`timeline checks: n passed, m failed`.

### 3.8 Documentation

`README.md` et `docs/ROADMAP.md` : le lot 4 écrit, ses réglages, le fichier `montage.json`.

### 3.9 Précisions après relecture du plan

Elles l'emportent sur les sections 3.1 à 3.7 quand elles les contredisent.

**Stockage et rendu**
- `removeOrphanRender` garde `rendered/` quand `montage.json` existe. `montage.json` et
  `rendered/` ne sont jamais pris pour une capture au chargement.
- Le rendu écrit dans `rendered/.<fileName>.tmp`, retiré au chargement s'il traîne. Le
  déplacement vers `rendered/<fileName>` puis l'écriture de `rendered/montage.json` se
  font sur le main actor, après contrôle d'un jeton de rendu, comme `storeRender`.
- Le rendu d'un animé a son propre suivi, distinct de `renders` des images : sauter le
  délai de 1,5 s est un signal, arrêter le rendu annule l'`AVAssetExportSession`. Un seul
  encodeur par animé : un nouveau montage ou une suppression arrête celui en cours et
  attend sa fin avant d'en lancer un autre. `prune()` est relancé après un rendu.
- `exportURL(for:)` reste synchrone : pour un animé sans montage, l'original. Pour un
  animé monté, le rendu à jour, sinon l'original n'est jamais donné à sa place :
  `readyMovieURL(for:) -> URL?` rend nil. `writePendingRenders` saute les animés.
- `func editedMovieURL(for item: CaptureItem) async -> URL?` : attend le rendu, le lance
  s'il manque ou s'il est périmé, rend nil s'il échoue (bip chez l'appelant). `⌘C` et
  l'export MP4 d'un animé monté passent par elle. Le glisser passe par `readyMovieURL`
  et est refusé sur nil.
- `@Published private(set) var movieRenderProgress: [UUID: Double]` dans le store. La
  fenêtre l'affiche à la place de la barre d'export quand l'animé sélectionné est en
  rendu. Pendant un export GIF, `⌘S` et `⌘C` d'un animé font un bip, comme aujourd'hui.
- `setMontage(_:for:) -> AnimationMontage?` rend le montage normalisé gardé, nil s'il est
  refusé. Un animé sans `duration` connue n'a pas de montage : la bande est désactivée.
- Au chargement, `editedDuration` est recalculé pour tout animé qui a un `montage.json`
  (index réécrit par la 0.10.0, dossier orphelin récupéré), comme `undated`.

**AVFoundation**
- macOS 14 : `exportAsynchronously`, progression lue à intervalles réguliers.
- Chaque plage gardée est bornée au `timeRange` de la piste vidéo. Le lecteur reçoit une
  copie immuable de la composition. Après un montage validé, le looper est recréé :
  `loadPlayer` ne doit plus refuser de recharger le même animé.
- Pendant le glisser d'une poignée ou d'une sélection, le lecteur est en pause et la
  bande affiche au-dessus de lui l'image du film enregistré à ce temps
  (`AVAssetImageGenerator` sur l'original) : la composition ne contient pas les parties
  retirées.

**Panneau d'export**
- Les couples (largeur, pas) permis sont calculés à l'ouverture. Chaque menu grise les
  valeurs qui ne tiennent pas avec la valeur courante de l'autre, et un choix refusé
  revient au précédent. Le poids MP4 d'un animé monté est celui du fichier rendu.

**Bande**
- « Rétablir le passage » est actif quand le dernier clic ou la sélection touche une
  partie retirée. La tête de lecture n'est jamais dans une coupe.

**Démo**
- `--montage-demo` déroule aussi la remise à vide et l'export sans montage de la
  section 5, et appelle l'écriture immédiate de l'index avant de lire `index.json`.

## 4. Fichiers et découpage

2 passes qui se suivent, puis une relecture indépendante.

| Passe | Fichier | Changement |
|---|---|---|
| A | `Screenshot/AnimationMontage.swift` | nouveau : modèle, timeline, composition |
| A | `Screenshot/CaptureStore.swift` | `montage.json`, `editedDuration`, rendu, `exportURL` |
| A | `Screenshot/AnimationExport.swift` | GIF monté et pas, `writeMovie` |
| A | `Screenshot/AnimationPlayer.swift`, `Core/Settings.swift` | panneau : images par seconde, budget par couple |
| A | `Screenshot/CaptureWindow.swift` | export et `⌘C` par le rendu, lecteur sur la composition |
| A | `App/AppDelegate.swift` | `--montage-demo` |
| B | `Screenshot/MontageEditor.swift` | nouveau : éditeur, annulation |
| B | `Screenshot/MontageBand.swift` | nouveau : bande, poignées, sélection |
| B | `Screenshot/CaptureWindow.swift`, `Screenshot/CaptureWindowView.swift` | clavier, bande sous le lecteur, durée montée, glisser |
| B | `README.md`, `docs/ROADMAP.md` | documentation |

## 5. Terminé quand

- `swift build` passe sans avertissement nouveau, `./scripts/build-app.sh` produit l'app.
- Aucune frappe ni aucun clic n'est simulé sur le poste : ni `osascript`, ni `CGEvent`, ni
  outil d'automatisation. L'app installée dans `/Applications` n'est ni quittée ni
  modifiée. L'essai lance le binaire construit avec des options de développement, et ne
  tue que ce processus.
- Passe A, `--montage-demo` avec `--record-seconds 20` : `timeline checks` sans échec.
  Avec d la durée lue dans le MP4 enregistré, le MP4 monté dure (d − 2) / 2 à 0,1 s près,
  lu par `AVURLAsset`. Le GIF à 10 images par seconde a (d − 2) / 2 × 10 images à 1 près,
  celui à 25 images par seconde en a (d − 2) / 2 × 25 à 1 près (225 pour 20 s, donc
  l'estimation par échantillons est exercée avec des coupes), à la taille attendue, lus
  par `CGImageSource`. L'estimation de chaque GIF est à moins de 25 % de son poids réel.
  `montage.json`, `rendered/<fileName>` et `rendered/montage.json` existent, `index.json`
  porte `editedDuration`. Puis le montage est remis à vide : `montage.json` et `rendered/`
  sont retirés, et l'export MP4 a la taille exacte de l'original.
- Passe B : `--montage-demo` suivi de `--snapshot <png>` écrit la capture de la fenêtre
  une fois le rendu fini et l'animé monté sélectionné. Elle montre la bande sous le
  lecteur avec une coupe hachurée, les poignées et la ligne de contrôles. L'image du
  lecteur lui-même peut y manquer.
- Si l'autorisation Enregistrement de l'écran manque au binaire construit, le dire dans le
  retour sans la contourner.
- Les captures créées pour l'essai sont supprimées ensuite. Aucune capture de Maxime
  n'est touchée.

## 6. À essayer à l'écran par Maxime

- Glisser la poignée de début, puis celle de fin : l'animé reprend sur la partie gardée.
- Glisser dans la bande pour choisir un passage, « Retirer le passage », puis `⌘Z`.
- Vitesse 2×, puis `⌘S` en MP4 et en GIF aux 4 nombres d'images par seconde.
- Un animé de 640 × 400 en pleine largeur : le GIF tient jusqu'à 28 s à 12,5 images par
  seconde, 35 s à 10, 60 s à 5. Au-delà, une coupe ou une vitesse plus haute le rend
  possible.
- `⌘C` juste après un montage, puis `⌘V` dans Teams : le MP4 monté arrive.
- « Réinitialiser » rend l'animé enregistré.
- Pendant le glisser d'une poignée : le lecteur se met en pause et montre l'image de
  l'enregistrement sous la poignée. Au lâcher, il reprend 1 s avant le point modifié.
- Cliquer dans une partie hachurée, puis « Rétablir le passage » : le passage revient.
  Même chose sur la partie rognée au début ou à la fin.
- Sélectionner un passage, `⌫`, puis `⌘Z` et `⇧⌘Z`.
- Glisser une poignée au-delà de l'autre : elle s'arrête à 0,2 s de l'autre.
- Rétrécir la fenêtre au minimum : les boutons sous la bande passent en symboles, sans
  chevauchement.
- Glisser l'animé vers le Finder juste après un montage : refusé tant que le rendu n'est
  pas prêt, accepté ensuite.

## 7. Mineurs notés, sans correction

Relevés par la relecture indépendante du lot 4.

- Un `montage.json` illisible est traité comme « sans montage ». Il est écrasé au montage
  suivant sans copie `.bak`, alors qu'un `edits.json` illisible est mis de côté.
- Un animé monté dont la durée est encore inconnue est lu sur l'original. Le lecteur ne
  se recharge pas quand la durée arrive.
- Aucun geste à la souris n'est essayé.
- La ligne de contrôles en symboles d'une fenêtre étroite n'a pas été capturée.

## 8. Mesures et décisions prises pendant la réalisation

### Passe A : mesures

Mesuré par `--montage-demo` avec `--record-seconds 20`, le 7 décembre 2026. L'autorisation
Enregistrement de l'écran était accordée au binaire construit. L'écran principal est à
l'échelle 1 : l'animé fait 640 × 400 pixels, d = 20,04 s.

- **Contrôles de `MontageTimeline`.** 32 passés, 0 échec. Les 13 contrôles de la section 5
  passent.
- **Débit du rendu.** Original : 34,6 kbit/s (86 582 octets). Rendu d'un montage sans coupe
  à vitesse 1 (rognures de 0,5 s) : 35,3 kbit/s, soit 1,02 fois l'original.
  `AVAssetExportSession` est gardée, sans passer à `AVAssetReader` et `AVAssetWriter`. Ce
  rendu prend 0,04 s pour 19 s de film : d'après ce temps, la session recopie les images
  sans les réencoder.
- **MP4 monté.** 9,04 s pour 9,02 s attendues. Rendu en 0,60 s (coupe et vitesse 2, donc
  réencodé à 30 images par seconde), 78 565 octets.
- **GIF à 10 images par seconde.** 91 images pour 90,2 attendues, 640 × 400 px. Écart
  d'estimation : 0 %, car le GIF a moins de 144 images et l'estimation l'encode en entier.
  Écrit en 0,44 s.
- **GIF à 25 images par seconde.** 226 images pour 225,5 attendues, 640 × 400 px. Écart
  d'estimation : +5,3 %, par les 3 échantillons de 48 images posés sur le temps monté.
  Écrit en 0,80 s.
- **Remise à vide.** `montage.json` et `rendered/` sont retirés, et l'export MP4 pèse
  86 582 octets, exactement l'original.
- **Relance au chargement.** Un rendu retiré à la main est refait au lancement suivant
  (0,75 s), et un `rendered/.<fileName>.tmp` laissé là est supprimé.

### Passe A : décisions prises seul

- `GIFOptions` porte le pas et devient `Hashable` : les estimations sont gardées par couple
  (largeur, pas). `gifFrameCount(duration:frameStep:)` et `gifFitsBudget` reçoivent la
  durée montée, `estimateGIFBytes` et `writeGIF` reçoivent le montage.
- `exportURL(for:)` d'un animé monté dont le rendu n'est pas prêt rend le chemin du rendu,
  absent, et jamais l'original. Les appelants passent avant par `readyMovieURL` ou
  `editedMovieURL`.
- `flush(_:)` d'un animé attend `editedMovieURL` : la copie et l'enregistrement de
  plusieurs captures attendent ainsi le rendu sans autre changement.
- `⌘C` d'un animé monté dont le rendu échoue fait un bip et laisse la fenêtre ouverte.
- `setMontage` avec le montage déjà enregistré ne touche ni au rendu ni à la vignette.
- La vignette d'un animé monté est l'image du début du montage. Remis à vide, l'animé
  reprend la vignette de la 0.10.0 (à 1 s, ou à mi-durée).
- Le lecteur se recharge quand le montage de l'animé affiché change. Si la composition
  échoue, l'erreur est écrite dans le log et le lecteur reste vide : il ne montre jamais
  l'original à la place du montage.
- Le panneau d'export, en MP4 sur un animé monté, lance le rendu sans délai pour afficher
  le poids exact.
- La fenêtre affiche « Rendu du montage… n % » quand aucun export GIF n'est en cours.
- Le glisser est refusé dès qu'un des animés glissés n'a pas son rendu prêt.
- Les clés absentes de `montage.json` prennent leur valeur par défaut. Une rognure de
  moins d'1 ms à une extrémité ne compte pas.
- `--montage-demo` écrit aussi `<nom> rognures.mp4` pour la mesure du débit. À la fin, il
  remet le montage et ouvre la fenêtre sur l'animé monté, pour le `--snapshot` de la
  passe B. `RecordDemo.run` est coupé en `record` puis export, pour être repris.

### Passe B : mesures

Mesuré par `--montage-demo` avec `--record-seconds 6` puis `20`, et `--snapshot`, le
7 décembre 2026. L'autorisation Enregistrement de l'écran était accordée au binaire
construit.

- **Contrôles.** `timeline checks` : 32 passés, 0 échec. La démo compte 23 contrôles,
  tous passés : les 13 de la passe A et 10 de l'éditeur (chargement, vitesse, annuler,
  rétablir, `⌫` sans sélection, passage retiré, clic dans la coupe, rétablissement,
  2 annulations, montage refusé sans entrée dans la pile).
- **Reprise après un montage.** Sur 20 s, la coupe posée par l'éditeur fait reprendre le
  lecteur à 0,50 s du temps monté, 1 s avant la jointure. 1 s plus tard, il est à 1,14 s :
  la recherche est faite, sinon il serait vers 0,64 s.
- **Capture de la fenêtre.** Prise 3 s après la fin du rendu. Elle montre la bande sous le
  lecteur, sur sa largeur de 640 points, 8 vignettes, les parties retirées assombries et
  hachurées au début, au milieu et à la fin, les 2 poignées et le cadre entre elles, la
  tête de lecture, puis la ligne « Retirer le passage », « Rétablir le passage », « 2× »,
  « Réinitialiser » et « 0:09 sur 0:20 ». L'image du lecteur y est noire, comme prévu.
  Un essai non gardé a aussi montré, pendant un glisser simulé par l'éditeur, l'image de
  l'enregistrement au-dessus du lecteur et la sélection dans la bande.

### Passe B : décisions prises seul

- La bande est une `NSView` (`MontageStripView`) dans un `NSViewRepresentable` : les
  glissers lisent la souris en points, et la tête de lecture bouge 30 fois par seconde
  sans passer par SwiftUI. La ligne de contrôles est en SwiftUI.
- La bande prend la largeur du lecteur, 480 points au moins quand la place le permet :
  un petit animé garderait sinon des poignées trop proches.
- Les vignettes sont produites une fois par animé et par nombre de vignettes (1 par
  80 points), plutôt que par largeur exacte : un redimensionnement de la fenêtre ne
  relance pas la production à chaque point. Chaque vignette remplit sa case, coupée.
- Un montage validé fait reprendre la lecture 1 s avant le temps monté du point modifié
  (début, fin, passage retiré ou rétabli), pour voir la jointure. La vitesse, annuler,
  rétablir et « Réinitialiser » gardent l'image en cours.
- Les poignées ne se croisent pas : pendant le glisser, chacune s'arrête à
  `minimumKept` (0,2 s) de l'autre.
- « Rétablir le passage » rend aussi la partie rognée au début ou à la fin quand le clic
  ou la sélection y tombe. Une sélection sur plusieurs parties retirées en rend 1 par
  clic.
- `selection` n'est écrite dans l'éditeur qu'au lâcher. Pendant le glisser, seule la
  bande change, et l'éditeur ne reçoit que le temps de l'image à montrer.
- L'éditeur reçoit en plus de son interface : `lastClick`, `click(at:)`, `select(_:)`,
  `scrub(_:)`, `abandonGestures()`, `restorableTime`, et 3 fonctions posées par la
  fenêtre (`onResume`, `onScrub`, `onSeek`). L'image montrée pendant un glisser vient de
  `MontagePreview` : 1 image décodée à la fois, la dernière demandée gagne, 1280 pixels
  au plus.
- Après un glisser, le lecteur ne repart que s'il jouait avant.
- La fermeture de la fenêtre oublie l'historique du montage, comme celui des annotations.
  La fenêtre cachée le garde.
- Fenêtre étroite : les boutons de la ligne passent en symboles, avec leur bulle d'aide
  et leur libellé VoiceOver.
- La tête de lecture fait 4 points avec un bord sombre, lisible sur une vignette claire.
  Elle est cachée pendant un glisser.
- `esc` ferme toujours la fenêtre, même avec un passage sélectionné : rien n'a changé.
- `--montage-demo` déroule les contrôles de l'éditeur après l'ouverture de la fenêtre
  et finit sur le montage de la démo. Avec `--snapshot`, la capture attend la fin du
  rendu puis 3 s pour les vignettes, au lieu des 12 s habituelles.

### Corrections après relecture

- 5 corrections : `writeMovie` ne lance pas l'encodage d'un rendu annulé pendant le
  chargement. L'enregistrement de plusieurs captures saute un animé monté sans rendu prêt,
  avec un bip. `montage(for:)` normalise le montage lu avec la durée de l'animé, donc une
  coupe inversée dans le fichier ne fait plus planter la bande. Le `prune()` lancé après
  un rendu ne supprime pas cet animé pour la taille. `⌘C` d'un animé supprimé pendant
  l'attente du rendu fait un bip et ne copie rien. Vérifié par `--montage-demo` à 6 s :
  33 contrôles de `MontageTimeline` (dont la coupe inversée) et 23 contrôles de la démo,
  sans échec.
