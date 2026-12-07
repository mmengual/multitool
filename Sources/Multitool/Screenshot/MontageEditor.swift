import AVFoundation
import Combine

/// The montage of the single selected animation: what the band edits, with
/// its undo history. Every validated change goes through `CaptureStore.setMontage`.
/// A drag in progress changes nothing here: only the band's own state moves.
@MainActor
final class MontageEditor: ObservableObject {
    @Published private(set) var montage = AnimationMontage()
    @Published var selection: ClosedRange<Double>?        // movie time, drawn in the band
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    /// The last click in the band, movie time: it can point at a removed part to restore.
    @Published private(set) var lastClick: Double?

    /// The animation edited, nil without a single selected animation.
    private(set) var item: CaptureItem?
    /// Changes when a drag in progress must be dropped: another animation, an undo or redo.
    private(set) var gestureEpoch = 0
    /// The recorded frame shown over the player during a drag.
    let preview = MontagePreview()

    /// Wired by the window. Before a change is saved: the movie time playback resumes from
    /// once the player reloads, nil afterwards to clear it.
    var onResume: (Double?) -> Void = { _ in }
    /// Wired by the window: true when a drag starts (the player pauses), false when it ends.
    var onScrub: (Bool) -> Void = { _ in }
    /// Wired by the window: a click puts the player at this movie time.
    var onSeek: (Double) -> Void = { _ in }

    private var undoStack: [AnimationMontage] = [] { didSet { canUndo = !undoStack.isEmpty } }
    private var redoStack: [AnimationMontage] = [] { didSet { canRedo = !redoStack.isEmpty } }
    private var scrubbing = false
    private let store = CaptureStore.shared
    private static let historyLimit = 50

    /// Seconds of the recorded movie. nil: no montage possible, the band is disabled.
    var duration: Double? {
        guard let duration = item?.duration, duration.isFinite, duration > 0 else { return nil }
        return duration
    }

    var isEnabled: Bool { duration != nil }

    var timeline: MontageTimeline? {
        duration.map { montage.timeline(duration: $0) }
    }

    /// The parts of the recorded movie left out, in movie time: before the start, the cuts, after the end.
    var removedRanges: [ClosedRange<Double>] {
        guard let duration else { return [] }
        var removed: [ClosedRange<Double>] = []
        if montage.start > 0 { removed.append(0...montage.start) }
        removed += montage.cuts.map { $0.from...$0.to }
        if let end = montage.end, end < duration { removed.append(end...duration) }
        return removed
    }

    /// A time inside the removed part touched by the selection, else by the last click.
    /// nil: "Rétablir le passage" has nothing to restore.
    var restorableTime: Double? {
        let removed = removedRanges
        if let selection, let part = removed.first(where: { $0.lowerBound < selection.upperBound
                                                             && $0.upperBound > selection.lowerBound }) {
            return (max(part.lowerBound, selection.lowerBound) + min(part.upperBound, selection.upperBound)) / 2
        }
        if let lastClick, isRemoved(lastClick) { return lastClick }
        return nil
    }

    /// The same test as `restoreCut(at:)`: a boundary counts with the part it closes.
    private func isRemoved(_ time: Double) -> Bool {
        guard isEnabled else { return false }
        if time < montage.start { return true }
        if let end = montage.end, time > end { return true }
        return montage.cuts.contains { $0.from <= time && time <= $0.to }
    }

    // MARK: Animation

    /// nil: no animation selected. The same animation keeps its history, and takes
    /// a montage written meanwhile by someone else.
    func load(_ item: CaptureItem?) {
        if let item, item.id == self.item?.id {
            self.item = item
            let stored = store.montage(for: item)
            if stored != montage { montage = stored }
            return
        }
        abandonGestures()
        self.item = item
        undoStack = []
        redoStack = []
        selection = nil
        lastClick = nil
        montage = item.map { store.montage(for: $0) } ?? AnimationMontage()
    }

    /// The drag in progress, if any, ends without writing anything.
    func abandonGestures() {
        gestureEpoch += 1
        scrub(nil)
    }

    // MARK: Gestures

    /// During a drag: the recorded frame at this movie time over the paused player.
    /// nil ends it, and the player plays on if it played before.
    func scrub(_ time: Double?) {
        if let time, let item, isEnabled {
            if !scrubbing {
                scrubbing = true
                onScrub(true)
            }
            preview.show(time, movie: store.fileURL(for: item))
        } else {
            preview.hide()
            if scrubbing {
                scrubbing = false
                onScrub(false)
            }
        }
    }

    /// Handle drag: `final` ends the drag, commits and saves. Before that, nothing is saved.
    func setStart(_ time: Double, final: Bool) {
        guard final else { scrub(time); return }
        scrub(nil)
        var next = montage
        next.start = time
        apply(next, point: time)
    }

    func setEnd(_ time: Double, final: Bool) {
        guard final else { scrub(time); return }
        scrub(nil)
        var next = montage
        next.end = time
        apply(next, point: time)
    }

    /// A click in the band: the player goes there, and a removed part clicked can be restored.
    func click(at time: Double) {
        selection = nil
        lastClick = time
        onSeek(time)
    }

    /// The end of a drag across the band: the passage selected.
    func select(_ range: ClosedRange<Double>) {
        lastClick = nil
        selection = range
    }

    // MARK: Changes

    /// Adds a cut over the selection. Without a selection, nothing.
    func removeSelection() {
        guard let selection else { return }
        var next = montage
        next.cuts.append(AnimationMontage.Cut(from: selection.lowerBound, to: selection.upperBound))
        if apply(next, point: selection.lowerBound) { self.selection = nil }
    }

    /// Removes the cut holding this time. Before the start, the start goes back to 0,
    /// after the end, the end goes back to the movie's end.
    func restoreCut(at time: Double) {
        var next = montage
        let point: Double
        if time < montage.start {
            next.start = 0
            point = 0
        } else if let end = montage.end, time > end {
            next.end = nil
            point = end
        } else if let cut = montage.cuts.first(where: { $0.from <= time && time <= $0.to }) {
            next.cuts.removeAll { $0 == cut }
            point = cut.from
        } else {
            return
        }
        apply(next, point: point)
    }

    func setSpeed(_ speed: Double) {
        var next = montage
        next.speed = speed
        apply(next, point: nil)
    }

    /// Back to the recorded movie, undoable.
    func reset() {
        apply(AnimationMontage(), point: nil)
    }

    // `current` is read before saving: the store's change reloads `montage` on the way.
    func undo() {
        abandonGestures()
        let current = montage
        guard let previous = undoStack.last, let kept = save(previous, point: nil) else { return }
        undoStack.removeLast()
        redoStack.append(current)
        montage = kept
    }

    func redo() {
        abandonGestures()
        let current = montage
        guard let next = redoStack.last, let kept = save(next, point: nil) else { return }
        redoStack.removeLast()
        undoStack.append(current)
        montage = kept
    }

    /// One validated change: one undo step, one write. A montage refused by the store,
    /// or equal to the current one, leaves everything as it was. Returns true when kept.
    /// `previous` is read before saving: the store's change reloads `montage` on the way.
    @discardableResult
    private func apply(_ next: AnimationMontage, point: Double?) -> Bool {
        let previous = montage
        guard let kept = save(next, point: point), kept != previous else { return false }
        undoStack.append(previous)
        if undoStack.count > Self.historyLimit { undoStack.removeFirst() }
        redoStack = []
        montage = kept
        return true
    }

    /// The store normalizes and writes; nil when it refuses. `point`: the movie time
    /// the reloaded player resumes from, nil for where it was.
    private func save(_ next: AnimationMontage, point: Double?) -> AnimationMontage? {
        guard let item, isEnabled else { return nil }
        onResume(point)
        defer { onResume(nil) }
        return store.setMontage(next, for: item)
    }
}

/// The recorded frame shown over the player while a handle or a selection is
/// dragged: the composition doesn't hold the removed parts. One frame decodes
/// at a time, the latest time asked wins.
@MainActor
final class MontagePreview: ObservableObject {
    @Published private(set) var image: CGImage?
    private var movie: URL?
    private var generator: AVAssetImageGenerator?
    private var wanted: Double?
    private var task: Task<Void, Never>?
    private var token = 0
    /// Large enough for the player, small enough to decode while the mouse moves.
    private static let maxPixels: CGFloat = 1280

    func show(_ time: Double, movie: URL) {
        if movie != self.movie || generator == nil {
            hide()
            self.movie = movie
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: movie))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: Self.maxPixels, height: Self.maxPixels)
            // The exact frame: the default tolerance falls back to a key frame.
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            self.generator = generator
        }
        wanted = time
        guard task == nil, let generator else { return }
        let generation = token
        task = Task { [weak self] in
            while let self, self.token == generation, let time = self.wanted {
                self.wanted = nil
                let image = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
                guard self.token == generation else { return }
                if let image { self.image = image }
            }
            if let self, self.token == generation { self.task = nil }
        }
    }

    /// The frame goes, and a decode under way is dropped.
    func hide() {
        token += 1
        task = nil
        wanted = nil
        if image != nil { image = nil }
    }
}
