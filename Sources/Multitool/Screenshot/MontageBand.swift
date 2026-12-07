import AppKit
import AVFoundation
import SwiftUI

/// Sizes of the montage band. Colors, spacing and radii come from Orbe.
enum MontageBandLayout {
    /// The strip of thumbnails.
    static let height: CGFloat = Orbe.Space.s10
    /// The strip, its gap and the row of controls under it.
    static let block: CGFloat = height + Orbe.Space.s3 + Orbe.Densite.controle
}

/// Under the player: the recorded movie as a strip, its removed parts hatched,
/// 2 handles for the start and the end, then the row of controls.
struct MontageBand: View {
    @ObservedObject var editor: MontageEditor
    let player: AVPlayer?

    var body: some View {
        VStack(spacing: Orbe.Space.s3) {
            MontageStrip(editor: editor, player: player, item: editor.item, montage: editor.montage,
                         selection: editor.selection)
                .frame(height: MontageBandLayout.height)
            ViewThatFits(in: .horizontal) {
                controls(compact: false)
                controls(compact: true)
            }
            .frame(height: Orbe.Densite.controle)
        }
        .disabled(!editor.isEnabled)
    }

    /// Too narrow for the labels, the buttons show their symbol only.
    private func controls(compact: Bool) -> some View {
        HStack(spacing: Orbe.Space.s3) {
            control("Retirer le passage", symbol: "scissors", compact: compact,
                    voiceOver: "Retirer le passage sélectionné") { editor.removeSelection() }
                .disabled(editor.selection == nil)
            control("Rétablir le passage", symbol: "arrow.uturn.backward", compact: compact,
                    voiceOver: "Rétablir le passage retiré") {
                if let time = editor.restorableTime { editor.restoreCut(at: time) }
            }
            .disabled(editor.restorableTime == nil)
            OrbeMenuPicker(selection: Binding(get: { editor.montage.speed }, set: { editor.setSpeed($0) }),
                           options: AnimationMontage.speeds.map { ($0, Self.speedText($0)) })
                .accessibilityLabel("Vitesse de l'animé")
                .help("Vitesse")
            Button { editor.reset() } label: { label("Réinitialiser", symbol: "arrow.counterclockwise", compact: compact) }
                .buttonStyle(.orbeDiscret)
                .disabled(editor.montage.isEmpty)
                .help("Réinitialiser le montage")
                .accessibilityLabel("Réinitialiser le montage")
            Spacer(minLength: Orbe.Space.s3)
            Text(durationText).orbe(.donnee, Orbe.texte2)
                .lineLimit(1)
                .fixedSize()
                .help("Durée montée sur durée enregistrée")
                .accessibilityLabel(durationVoiceOver)
        }
    }

    private func control(_ title: String, symbol: String, compact: Bool, voiceOver: String,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) { label(title, symbol: symbol, compact: compact) }
            .buttonStyle(.orbe)
            .help(voiceOver)
            .accessibilityLabel(voiceOver)
    }

    @ViewBuilder
    private func label(_ title: String, symbol: String, compact: Bool) -> some View {
        if compact {
            Image(systemName: symbol)
        } else {
            Text(title).lineLimit(1).fixedSize()
        }
    }

    /// "0,5×", "1×", "1,5×".
    private static func speedText(_ speed: Double) -> String {
        (speed == speed.rounded() ? String(Int(speed)) : String(speed).replacingOccurrences(of: ".", with: ",")) + "×"
    }

    private var durations: (edited: Double, recorded: Double)? {
        guard let duration = editor.duration, let timeline = editor.timeline else { return nil }
        return (timeline.duration, duration)
    }

    /// "0:12 sur 0:20": edited on recorded.
    private var durationText: String {
        guard let durations else { return "–:–" }
        return "\(animationDurationText(durations.edited)) sur \(animationDurationText(durations.recorded))"
    }

    private var durationVoiceOver: String {
        guard let durations else { return "Durée inconnue" }
        return "Durée montée \(animationDurationText(durations.edited)) sur \(animationDurationText(durations.recorded)) enregistrées"
    }
}

/// The recorded frame over the player while a handle or a selection is dragged.
struct MontagePreviewImage: View {
    @ObservedObject var preview: MontagePreview

    var body: some View {
        if let image = preview.image {
            Image(decorative: image, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .allowsHitTesting(false)
        }
    }
}

// MARK: - Strip

/// The strip is an AppKit view: the drags need the mouse's place in points, and
/// the playhead moves 30 times a second without going through SwiftUI.
private struct MontageStrip: NSViewRepresentable {
    let editor: MontageEditor
    let player: AVPlayer?
    // Passed for SwiftUI to update the view when they change.
    let item: CaptureItem?
    let montage: AnimationMontage
    let selection: ClosedRange<Double>?

    func makeNSView(context: Context) -> MontageStripView {
        let view = MontageStripView()
        view.editor = editor
        return view
    }

    func updateNSView(_ view: MontageStripView, context: Context) {
        view.update(item: item, montage: montage, selection: selection, player: player)
    }

    static func dismantleNSView(_ view: MontageStripView, coordinator: ()) {
        view.update(item: nil, montage: AnimationMontage(), selection: nil, player: nil)
    }
}

final class MontageStripView: NSView {
    weak var editor: MontageEditor?

    private enum Drag {
        case start(Double)
        case end(Double)
        /// Mouse down outside the handles: a click until the mouse moves.
        case press(Double, x: CGFloat)
        case select(anchor: Double, current: Double)
    }

    private enum Style {
        static let handle: CGFloat = 10           // width of a handle
        static let grip: CGFloat = 2              // the line in a handle
        static let frame: CGFloat = 2             // the accent frame from start to end
        static let hit: CGFloat = 8               // a handle answers this far around its edge
        static let dragThreshold: CGFloat = 3     // a press that moves less is a click
        static let thumbnailWidth = Orbe.Space.s11
        static let hatchStep: CGFloat = 6
        static let shade = 0.62                    // opacity of a removed part
        static let hatch = 0.35                    // opacity of its hatching
        static let playhead: CGFloat = 4
        static let playheadEdge: CGFloat = 1
    }

    private var item: CaptureItem?
    private var montage = AnimationMontage()
    private var selection: ClosedRange<Double>?
    private var drag: Drag?
    private var dragEpoch = 0

    private weak var player: AVPlayer?
    private var timeObserver: Any?
    private let playheadView = NSView()
    private var playhead: Double?

    private struct ThumbnailKey: Equatable { let item: UUID; let count: Int }
    private var thumbnailKey: ThumbnailKey?
    private var thumbnails: [CGImage?] = []
    private var thumbnailTask: Task<Void, Never>?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        playheadView.wantsLayer = true
        playheadView.layer?.backgroundColor = NSColor(Orbe.texte).cgColor
        // A dark edge keeps it visible over a light thumbnail.
        playheadView.layer?.borderColor = NSColor(Orbe.chrome).cgColor
        playheadView.layer?.borderWidth = Style.playheadEdge
        playheadView.isHidden = true
        addSubview(playheadView)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Bande de montage")
        setAccessibilityHelp("Glisser les poignées pour rogner le début et la fin, glisser dans la bande pour choisir un passage, cliquer pour placer la lecture.")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    private var duration: Double? {
        guard let duration = item?.duration, duration.isFinite, duration > 0 else { return nil }
        return duration
    }

    // MARK: Update

    func update(item: CaptureItem?, montage: AnimationMontage, selection: ClosedRange<Double>?, player: AVPlayer?) {
        if item?.id != self.item?.id {
            // Another animation: its drag and its thumbnails go.
            drag = nil
            thumbnailTask?.cancel()
            thumbnailTask = nil
            thumbnailKey = nil
            thumbnails = []
            playhead = nil
        }
        self.item = item
        self.montage = montage
        self.selection = selection
        if player !== self.player { observe(player) }
        refreshThumbnails()
        placePlayhead()
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        refreshThumbnails()
        placePlayhead()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshThumbnails()
    }

    // MARK: Time and place

    private func x(of time: Double) -> CGFloat {
        guard let duration else { return 0 }
        return bounds.minX + bounds.width * CGFloat(min(max(time / duration, 0), 1))
    }

    private func time(at x: CGFloat) -> Double {
        guard let duration, bounds.width > 0 else { return 0 }
        return duration * Double(min(max((x - bounds.minX) / bounds.width, 0), 1))
    }

    /// The montage shown: the committed one, with the handle being dragged.
    private var shownMontage: AnimationMontage {
        var shown = montage
        switch drag {
        case .start(let time): shown.start = time
        case .end(let time): shown.end = time
        default: break
        }
        return shown
    }

    private var shownSelection: ClosedRange<Double>? {
        if case .select(let anchor, let current) = drag { return min(anchor, current)...max(anchor, current) }
        return selection
    }

    // MARK: Playhead

    private func observe(_ player: AVPlayer?) {
        if let timeObserver, let old = self.player { old.removeTimeObserver(timeObserver) }
        timeObserver = nil
        self.player = player
        playhead = nil
        guard let player else { placePlayhead(); return }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30),
                                                      queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.playerMoved(time.seconds) }
        }
    }

    /// The edited time of the player, placed in movie time: never inside a removed part.
    private func playerMoved(_ seconds: Double) {
        guard let duration, seconds.isFinite else { return }
        let time = montage.timeline(duration: duration).movieTime(ofEditedTime: seconds)
        guard time != playhead else { return }
        playhead = time
        placePlayhead()
    }

    private func placePlayhead() {
        guard let playhead, duration != nil, drag == nil, player != nil else {
            playheadView.isHidden = true
            return
        }
        playheadView.isHidden = false
        let x = min(max(x(of: playhead) - Style.playhead / 2, bounds.minX), bounds.maxX - Style.playhead)
        playheadView.frame = NSRect(x: x, y: bounds.minY, width: Style.playhead, height: bounds.height)
    }

    // MARK: Thumbnails

    /// One series per animation and per number of thumbnails the width holds, made
    /// off the main actor, dropped when the animation changes.
    private func refreshThumbnails() {
        guard let item, let duration, window != nil, bounds.width > 0, bounds.height > 0 else { return }
        let count = max(1, Int((bounds.width / Style.thumbnailWidth).rounded()))
        let key = ThumbnailKey(item: item.id, count: count)
        guard key != thumbnailKey else { return }
        thumbnailKey = key
        thumbnailTask?.cancel()
        let scale = window?.backingScaleFactor ?? 2
        let side = max(bounds.width / CGFloat(count), bounds.height) * scale
        let movie = CaptureStore.shared.fileURL(for: item)
        thumbnailTask = Task { [weak self] in
            let images = await Self.makeThumbnails(movie: movie, duration: duration, count: count,
                                                   maxPixels: side)
            guard let self, !Task.isCancelled, self.thumbnailKey == key else { return }
            self.thumbnails = images
            self.needsDisplay = true
        }
    }

    /// Off the main actor: one frame at the middle of each slot, near enough.
    private nonisolated static func makeThumbnails(movie: URL, duration: Double, count: Int,
                                                   maxPixels: CGFloat) async -> [CGImage?] {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: movie))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixels, height: maxPixels)
        let slot = duration / Double(count)
        let tolerance = CMTime(seconds: slot / 2, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        var images: [CGImage?] = []
        for index in 0..<count {
            if Task.isCancelled { return [] }
            let time = CMTime(seconds: (Double(index) + 0.5) * slot, preferredTimescale: 600)
            images.append(try? await generator.image(at: time).image)
        }
        return images
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        // Since macOS 14, dirtyRect can reach past the view: drawing stays in its bounds.
        let area = dirtyRect.intersection(bounds)
        guard !area.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        let shape = NSBezierPath(roundedRect: bounds, xRadius: Orbe.Rayon.xs, yRadius: Orbe.Rayon.xs)
        shape.addClip()
        NSColor(Orbe.surface).setFill()
        area.fill()

        drawThumbnails(context)
        guard let duration else {
            NSColor(Orbe.filetFort).setStroke()
            shape.lineWidth = 1
            shape.stroke()
            return
        }
        let shown = shownMontage
        let start = min(max(shown.start, 0), duration)
        let end = min(max(shown.end ?? duration, start), duration)
        var removed: [ClosedRange<Double>] = []
        if start > 0 { removed.append(0...start) }
        removed += shown.cuts.compactMap { cut in
            let from = max(cut.from, start), to = min(cut.to, end)
            return to > from ? from...to : nil
        }
        if end < duration { removed.append(end...duration) }
        for part in removed { drawRemoved(rect(from: part.lowerBound, to: part.upperBound), context) }

        if let selection = shownSelection {
            let rect = rect(from: selection.lowerBound, to: selection.upperBound)
            NSColor(Orbe.accent).withAlphaComponent(Orbe.Etat.haloBordure / 2).setFill()
            rect.fill()
            NSColor(Orbe.accent).setStroke()
            let outline = NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5))
            outline.lineWidth = 1
            outline.stroke()
        }

        drawHandles(start: x(of: start), end: x(of: end))
        NSColor(Orbe.filetFort).setStroke()
        shape.lineWidth = 1
        shape.stroke()
    }

    private func rect(from: Double, to: Double) -> NSRect {
        let left = x(of: from)
        return NSRect(x: left, y: bounds.minY, width: max(0, x(of: to) - left), height: bounds.height)
    }

    /// Each thumbnail fills its slot, cut to it.
    private func drawThumbnails(_ context: CGContext) {
        guard !thumbnails.isEmpty else { return }
        let slot = bounds.width / CGFloat(thumbnails.count)
        for (index, image) in thumbnails.enumerated() {
            guard let image, image.width > 0, image.height > 0 else { continue }
            let cell = NSRect(x: bounds.minX + CGFloat(index) * slot, y: bounds.minY, width: slot, height: bounds.height)
            let fill = max(cell.width / CGFloat(image.width), cell.height / CGFloat(image.height))
            let size = NSSize(width: CGFloat(image.width) * fill, height: CGFloat(image.height) * fill)
            let target = NSRect(x: cell.midX - size.width / 2, y: cell.midY - size.height / 2,
                                width: size.width, height: size.height)
            context.saveGState()
            context.clip(to: cell)
            NSImage(cgImage: image, size: size).draw(in: target, from: .zero, operation: .sourceOver,
                                                     fraction: 1, respectFlipped: true, hints: nil)
            context.restoreGState()
        }
    }

    /// Darkened and hatched: this part of the recording is left out.
    private func drawRemoved(_ rect: NSRect, _ context: CGContext) {
        guard rect.width > 0 else { return }
        context.saveGState()
        context.clip(to: rect)
        NSColor(Orbe.chrome).withAlphaComponent(Style.shade).setFill()
        rect.fill()
        let hatch = NSBezierPath()
        var x = rect.minX - rect.height
        while x < rect.maxX {
            hatch.move(to: NSPoint(x: x, y: rect.maxY))
            hatch.line(to: NSPoint(x: x + rect.height, y: rect.minY))
            x += Style.hatchStep
        }
        hatch.lineWidth = 1
        NSColor(Orbe.texte2).withAlphaComponent(Style.hatch).setStroke()
        hatch.stroke()
        context.restoreGState()
    }

    /// An accent frame from the start to the end, a handle on each side, inside it.
    private func drawHandles(start: CGFloat, end: CGFloat) {
        let accent = NSColor(Orbe.accent)
        accent.setFill()
        let frameTop = NSRect(x: start, y: bounds.minY, width: max(0, end - start), height: Style.frame)
        let frameBottom = NSRect(x: start, y: bounds.maxY - Style.frame, width: max(0, end - start), height: Style.frame)
        frameTop.fill()
        frameBottom.fill()
        let width = min(Style.handle, max(Style.frame, (end - start) / 2))
        for left in [start, end - width] {
            let handle = NSRect(x: left, y: bounds.minY, width: width, height: bounds.height)
            accent.setFill()
            NSBezierPath(roundedRect: handle, xRadius: Style.grip, yRadius: Style.grip).fill()
            NSColor(Orbe.surAccent).setFill()
            let grip = NSRect(x: handle.midX - Style.grip / 2, y: handle.midY - bounds.height / 6,
                              width: Style.grip, height: bounds.height / 3)
            NSBezierPath(roundedRect: grip, xRadius: Style.grip / 2, yRadius: Style.grip / 2).fill()
        }
    }

    // MARK: Mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The resize cursor over the handles.
    override func resetCursorRects() {
        guard duration != nil else { return }
        let start = x(of: montage.start), end = x(of: montage.end ?? duration ?? 0)
        for x in [start, end] {
            addCursorRect(NSRect(x: x - Style.hit, y: bounds.minY, width: 2 * Style.hit, height: bounds.height),
                          cursor: .resizeLeftRight)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let duration, let editor, editor.isEnabled else { return }
        let point = convert(event.locationInWindow, from: nil)
        dragEpoch = editor.gestureEpoch
        let start = montage.start, end = montage.end ?? duration
        let toStart = abs(point.x - x(of: start)), toEnd = abs(point.x - x(of: end))
        if min(toStart, toEnd) <= Style.hit {
            // The nearer handle; on a tie, the one on the side of the mouse.
            let pickStart = toStart < toEnd || (toStart == toEnd && point.x <= x(of: start))
            drag = pickStart ? .start(start) : .end(end)
            editor.scrub(pickStart ? start : end)
        } else {
            drag = .press(time(at: point.x), x: point.x)
        }
        placePlayhead()
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let duration, let editor, let drag else { return }
        guard editor.gestureEpoch == dragEpoch else { abandon(); return }
        let point = convert(event.locationInWindow, from: nil)
        let time = time(at: point.x)
        // The handles never cross: the montage keeps its minimum between them.
        let start = montage.start, end = montage.end ?? duration
        switch drag {
        case .start:
            let clamped = min(max(time, 0), max(0, end - AnimationMontage.minimumKept))
            self.drag = .start(clamped)
            editor.setStart(clamped, final: false)
        case .end:
            let clamped = max(min(time, duration), min(duration, start + AnimationMontage.minimumKept))
            self.drag = .end(clamped)
            editor.setEnd(clamped, final: false)
        case .press(let anchor, let x):
            guard abs(point.x - x) >= Style.dragThreshold else { return }
            self.drag = .select(anchor: anchor, current: time)
            editor.scrub(time)
        case .select(let anchor, _):
            self.drag = .select(anchor: anchor, current: time)
            editor.scrub(time)
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let editor, let drag else { return }
        self.drag = nil
        defer {
            placePlayhead()
            window?.invalidateCursorRects(for: self)
            needsDisplay = true
        }
        guard editor.gestureEpoch == dragEpoch else { editor.scrub(nil); return }
        switch drag {
        case .start(let time): editor.setStart(time, final: true)
        case .end(let time): editor.setEnd(time, final: true)
        case .press(let time, _): editor.click(at: time)
        case .select(let anchor, let current):
            editor.scrub(nil)
            if anchor != current { editor.select(min(anchor, current)...max(anchor, current)) }
        }
    }

    /// The animation changed or the history moved under the drag: it ends without a change.
    private func abandon() {
        drag = nil
        editor?.scrub(nil)
        placePlayhead()
        needsDisplay = true
    }
}
