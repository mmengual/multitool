import AppKit
import AVFoundation
import Combine
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// The captures window: history by day on the left, the selected capture on
/// the right. It opens after each capture and acts as a regular app window.
@MainActor
final class CaptureWindowController: NSObject, NSWindowDelegate {
    static let shared = CaptureWindowController()
    let model = CaptureWindowModel()
    private var window: NSWindow?
    private var keyMonitor: Any?

    /// Lets the quit validate a text without creating the window and its model.
    private static var created = false

    private override init() {
        super.init()
        Self.created = true
        model.onClose = { [weak self] in self?.close() }
    }

    /// On quit, before the index is saved: the text being typed is kept, and
    /// the pending renders are written.
    static func prepareForQuit() {
        if created {
            shared.model.editor.commitText()
            shared.model.cancelExport()
        }
        // The export can't clean up after itself once the app is gone.
        AnimationExporter.removeTemporaryFiles()
        if CaptureStore.isLoaded { CaptureStore.shared.writePendingRenders() }
    }

    /// nil keeps the selection, or picks the newest.
    func show(selecting id: UUID? = nil) {
        let window = self.window ?? makeWindow()
        self.window = window
        model.window = window
        model.prepare(selecting: id)
        installKeyMonitor()
        DockPresence.windowOpened(.captures)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    /// Out of sight for a capture, without `windowClosed`: the Dock icon would
    /// leave and come back at each capture of a series. The annotation history stays.
    func hide() {
        model.editor.commitText()
        model.editor.abandonGestures()
        model.montageEditor.abandonGestures()
        model.releasePlayer()
        window?.orderOut(nil)
    }

    /// Really closes: back to a menu bar app if no other big window is open.
    func close() {
        window?.close()
    }

    var isVisible: Bool { window?.isVisible ?? false }

    var windowNumber: CGWindowID? {
        guard let window, window.windowNumber > 0 else { return nil }
        return CGWindowID(window.windowNumber)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1040, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = "Captures d'écran"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 760, height: 480)
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(Orbe.fond)
        window.contentViewController = NSHostingController(rootView: CaptureWindowView(model: model))
        window.setContentSize(NSSize(width: 1040, height: 700))
        window.center()
        window.setFrameAutosaveName("MultitoolCaptures")
        window.delegate = self
        return window
    }

    func windowWillClose(_ notification: Notification) {
        removeKeyMonitor()
        model.releasePlayer()
        // The text being typed is kept, the undo histories start over.
        model.editor.reset()
        model.montageEditor.load(nil)
        DockPresence.windowClosed(.captures)
    }

    /// `--annotate-demo`: a plain capture made for the test, never one of the
    /// user's, with one shape of each kind, and the window on it.
    func showAnnotationDemo() {
        Task {
            let store = CaptureStore.shared
            guard let image = Self.demoImage(width: 1600, height: 1000),
                  let item = await store.add(image: image, scale: 2) else { return }
            func shape(_ shape: Annotation.Shape, _ start: CGPoint, _ end: CGPoint, _ color: String,
                       _ weight: Int, _ text: String? = nil) -> Annotation {
                Annotation(id: UUID(), shape: shape, start: start, end: end, color: color, weight: weight, text: text)
            }
            let edits = CaptureEdits(annotations: [
                shape(.rectangle, CGPoint(x: 60, y: 60), CGPoint(x: 320, y: 220), "red", 2),
                shape(.ellipse, CGPoint(x: 380, y: 70), CGPoint(x: 700, y: 230), "blue", 3),
                shape(.arrow, CGPoint(x: 120, y: 440), CGPoint(x: 400, y: 280), "green", 2),
                shape(.text, CGPoint(x: 460, y: 300), .zero, "black", 2, "Démo annotée\nà l'endroit"),
            ])
            store.setEdits(edits, for: item)
            Log.screenshot.info("annotate demo: capture \(item.id.uuidString, privacy: .public)")
            show(selecting: item.id)
        }
    }

    /// A plain white image, made in memory.
    private static func demoImage(width: Int, height: Int) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.setFillColor(AnnotationPalette.color("white").cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    // MARK: Keyboard

    /// The one keyboard router of the window. A local monitor runs before the
    /// Edit menu, which would otherwise take ⌘C and ⌘A.
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.window, event.window === window else { return event }
            return self.handle(event) ? nil : event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// Returns true when the key was handled here.
    private func handle(_ event: NSEvent) -> Bool {
        let editor = model.editor
        // While a text is typed, every key goes to its field: ↩, ⇧↩, esc, ⌘C, ⌘V, ⌘A, ⌘Z.
        if editor.isEditingText { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let cmd = flags.contains(.command)
        // ⇧ and caps lock don't count.
        let plain = flags.isDisjoint(with: [.command, .control, .option])
        if model.selectedAnimation != nil, let handled = handleAnimation(event, cmd: cmd, plain: plain) {
            return handled
        }
        switch event.keyCode {
        case 125: model.move(1, extending: flags.contains(.shift)); return true    // ↓
        case 126: model.move(-1, extending: flags.contains(.shift)); return true   // ↑
        case 53:                                                                   // ⎋
            if editor.selectedID != nil { editor.selectedID = nil } else { close() }
            return true
        case 51 where cmd: model.deleteSelection(); return true                    // ⌘⌫
        case 51 where plain, 117 where plain: editor.deleteSelected(); return true // ⌫ ⌦
        default: break
        }
        guard let chars = event.charactersIgnoringModifiers?.lowercased() else { return false }
        if plain, let tool = AnnotationTool(key: chars) {
            editor.tool = tool
            return true
        }
        guard cmd else { return false }
        switch chars {
        case "z": if flags.contains(.shift) { editor.redo() } else { editor.undo() }
        case "c": model.copySelectionAndClose()
        case "s": model.saveSelection()
        case "p": model.togglePinSelection()
        case "a": model.selectAll()
        case "w": close()
        default: return false
        }
        return true
    }

    /// 1 animation selected: Space plays or pauses, ⌫ removes the selected passage,
    /// ⌘Z and ⇧⌘Z undo and redo the montage, the annotation keys are swallowed
    /// without effect. nil: the general router decides.
    private func handleAnimation(_ event: NSEvent, cmd: Bool, plain: Bool) -> Bool? {
        let montage = model.montageEditor
        switch event.keyCode {
        case 49 where plain: model.togglePlayback(); return true                  // space
        case 53: close(); return true                                             // ⎋
        case 51 where plain, 117 where plain: montage.removeSelection(); return true // ⌫ ⌦
        default: break
        }
        guard let chars = event.charactersIgnoringModifiers?.lowercased() else { return nil }
        if plain, AnnotationTool(key: chars) != nil { return true }
        if cmd, chars == "z" {                                                    // ⌘Z ⇧⌘Z
            if event.modifierFlags.contains(.shift) { montage.redo() } else { montage.undo() }
            return true
        }
        return nil
    }
}

/// What the captures window shows and does: the selection and its actions.
@MainActor
final class CaptureWindowModel: ObservableObject {
    @Published var selection: Set<UUID> = [] {
        didSet { if selection != oldValue { updatePreview() } }
    }
    @Published private(set) var items: [CaptureItem] = []
    /// The full image of the selected capture, decoded off the main thread.
    @Published private(set) var preview: NSImage?
    /// false while the thumbnail stands in for the full image.
    @Published private(set) var previewIsFinal = false
    /// Non-nil when the single selection is an animation.
    @Published private(set) var player: AVPlayer?
    /// A GIF export is running: its progress, 0 to 1.
    @Published private(set) var exportProgress: Double?
    /// The annotations of the single selected capture.
    let editor = AnnotationEditor()
    /// The montage of the single selected animation.
    let montageEditor = MontageEditor()
    /// The capture the arrows move from, and the end a ⇧ extension starts from.
    private(set) var cursor: UUID?
    private var anchor: UUID?
    private var previewID: UUID?
    /// The loop of `player`, the animation it plays and the montage it plays it with.
    private var looper: AVPlayerLooper?
    private var playerID: UUID?
    private var playerMontage: AnimationMontage?
    /// Tells the composition of the current player from a late one.
    private var playerToken = 0
    /// Movie time the next player of the same animation starts from, set by the montage editor.
    private var resumeMovieTime: Double?
    /// The player played when a drag in the band paused it.
    private var playedBeforeScrub = false
    private var exportTask: Task<Void, Never>?
    /// Tells a late progress report of a finished export from the current one.
    private var exportToken = 0

    var onClose: () -> Void = {}
    weak var window: NSWindow?

    private let store = CaptureStore.shared
    private let thumbnails = NSCache<NSUUID, NSImage>()
    private var cancellables: Set<AnyCancellable> = []

    init() {
        store.$items
            .sink { [weak self] items in self?.storeChanged(items) }
            .store(in: &cancellables)
        store.$movieRenderProgress
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        montageEditor.onResume = { [weak self] time in self?.resumeMovieTime = time }
        montageEditor.onScrub = { [weak self] active in self?.scrubChanged(active) }
        montageEditor.onSeek = { [weak self] time in self?.seek(toMovieTime: time) }
    }

    private func storeChanged(_ items: [CaptureItem]) {
        // A replaced element was rendered again: its cached thumbnail is outdated.
        let old = Dictionary(self.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for item in items where old[item.id].map({ $0 != item }) ?? false {
            thumbnails.removeObject(forKey: item.id as NSUUID)
        }
        self.items = items
        let ids = Set(items.map(\.id))
        if !selection.isSubset(of: ids) { selection.formIntersection(ids) }
        if let cursor, !ids.contains(cursor) { self.cursor = nil }
        if let anchor, !ids.contains(anchor) { self.anchor = nil }
        // The montage editor follows the animation, and takes a montage written meanwhile.
        montageEditor.load(selectedAnimation)
        // A new montage of the animation playing: the player takes it.
        if let animation = selectedAnimation, player != nil, playerID == animation.id,
           store.montage(for: animation) != playerMontage {
            loadPlayer(for: animation)
        }
    }

    /// "Aujourd'hui", "Hier", then the date, newest day first.
    var days: [(title: String, items: [CaptureItem])] {
        let calendar = Calendar.current
        var result: [(title: String, items: [CaptureItem])] = []
        var current: Date?
        for item in items {
            let day = calendar.startOfDay(for: item.createdAt)
            if day != current {
                result.append((title: Self.dayTitle(day, calendar: calendar), items: []))
                current = day
            }
            result[result.count - 1].items.append(item)
        }
        return result
    }

    private static func dayTitle(_ day: Date, calendar: Calendar) -> String {
        if calendar.isDateInToday(day) { return "Aujourd'hui" }
        if calendar.isDateInYesterday(day) { return "Hier" }
        let text = dayFormatter.string(from: day)
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "EEEE d MMMM yyyy"
        return f
    }()

    var selectedItems: [CaptureItem] { items.filter { selection.contains($0.id) } }

    /// The single selected capture when it is an animation.
    var selectedAnimation: CaptureItem? {
        guard selection.count == 1, let item = selectedItems.first, item.kind == .animation else { return nil }
        return item
    }

    /// The annotated file when there is one, else the original.
    func exportURL(for item: CaptureItem) -> URL { store.exportURL(for: item) }

    /// What a drag hands out: nil for an edited animation whose render isn't ready.
    func dragURL(for item: CaptureItem) -> URL? {
        item.kind == .animation ? store.readyMovieURL(for: item) : store.exportURL(for: item)
    }

    /// The render of the selected edited animation, 0 to 1, while it encodes.
    var renderProgress: Double? {
        selectedAnimation.flatMap { store.movieRenderProgress[$0.id] }
    }

    func thumbnail(for item: CaptureItem) -> NSImage? {
        let key = item.id as NSUUID
        if let cached = thumbnails.object(forKey: key) { return cached }
        guard let image = NSImage(contentsOf: store.thumbnailURL(for: item)) else { return nil }
        thumbnails.setObject(image, forKey: key)
        return image
    }

    // MARK: Selection

    /// Called when the window opens: a given capture, else the current
    /// selection, else the newest.
    func prepare(selecting id: UUID?) {
        if let id, items.contains(where: { $0.id == id }) {
            selectOnly(id)
        } else if selection.isEmpty, let newest = items.first {
            selectOnly(newest.id)
        }
        // After a close, the selection is the same but the editor was reset,
        // and the player released.
        if let animation = selectedAnimation {
            editor.load(nil)
            montageEditor.load(animation)
            loadPlayer(for: animation)
        } else {
            editor.load(selection.count == 1 ? selectedItems.first : nil)
            montageEditor.load(nil)
        }
    }

    /// A click in the grid: the grid already applied ⌘ and ⇧.
    func select(_ ids: Set<UUID>, clicked: UUID?) {
        if let clicked {
            cursor = clicked
            anchor = clicked
        }
        selection = ids
    }

    func selectAll() {
        selection = Set(items.map(\.id))
    }

    private func selectOnly(_ id: UUID?) {
        cursor = id
        anchor = id
        selection = id.map { [$0] } ?? []
    }

    func move(_ delta: Int, extending: Bool) {
        guard !items.isEmpty else { return }
        let target: Int
        if let cursor, let index = items.firstIndex(where: { $0.id == cursor }) {
            target = min(max(index + delta, 0), items.count - 1)
        } else {
            target = delta > 0 ? 0 : items.count - 1
        }
        let id = items[target].id
        if extending, let anchor, let start = items.firstIndex(where: { $0.id == anchor }) {
            cursor = id
            selection = Set(items[min(start, target)...max(start, target)].map(\.id))
        } else {
            selectOnly(id)
        }
    }

    // MARK: Actions

    /// 1 capture: PNG and TIFF data plus the file URL. Several: the file URLs.
    /// The annotated files, once their pending render is written.
    /// An edited animation waits for its rendered movie, and is never replaced by the original.
    func copySelectionAndClose() {
        editor.commitText()
        let chosen = selectedItems
        guard !chosen.isEmpty else { return }
        // A movie render next to the GIF encoder would add to its memory peak.
        if exportTask != nil, chosen.contains(where: { $0.kind == .animation }) {
            NSSound.beep()
            return
        }
        Task {
            for item in chosen { await store.flush(item) }
            // Deleted while its render was awaited, or without a render: nothing copied.
            let present = Set(store.items.map(\.id))
            if chosen.contains(where: { $0.kind == .animation
                    && (!present.contains($0.id) || store.readyMovieURL(for: $0) == nil) }) {
                NSSound.beep()
                return
            }
            copy(chosen)
            onClose()
        }
    }

    private func copy(_ chosen: [CaptureItem]) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if chosen.count == 1, chosen[0].kind == .animation {
            // The MP4 file itself: pasted in Teams or the Finder, it arrives as a file.
            pasteboard.writeObjects([store.exportURL(for: chosen[0]) as NSURL])
        } else if chosen.count == 1 {
            let url = store.exportURL(for: chosen[0])
            let entry = NSPasteboardItem()
            if let png = try? Data(contentsOf: url) {
                entry.setData(png, forType: .png)
                // The TIFF keeps the PNG's resolution: apps that only take TIFF
                // paste a Retina capture at its size in points too.
                if let tiff = NSBitmapImageRep(data: png)?.tiffRepresentation { entry.setData(tiff, forType: .tiff) }
            }
            entry.setString(url.absoluteString, forType: .fileURL)
            pasteboard.writeObjects([entry])
        } else {
            pasteboard.writeObjects(chosen.map { store.exportURL(for: $0) as NSURL })
        }
    }

    /// 1 capture: a save panel. Several: a folder to save them in.
    func saveSelection() {
        editor.commitText()
        let chosen = selectedItems
        guard let window, window.attachedSheet == nil, !chosen.isEmpty else { return }
        // One GIF export at a time.
        if exportTask != nil {
            NSSound.beep()
            return
        }
        if chosen.count == 1, chosen[0].kind == .animation {
            saveAnimation(chosen[0], in: window)
        } else if chosen.count == 1 {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = chosen[0].fileName
            panel.allowedContentTypes = [.png]
            panel.canCreateDirectories = true
            panel.beginSheetModal(for: window) { [weak self] response in
                guard response == .OK, let url = panel.url else { return }
                self?.export(chosen, to: url.deletingLastPathComponent(), name: url.lastPathComponent)
            }
        } else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.allowsMultipleSelection = false
            panel.prompt = "Enregistrer ici"
            panel.message = "Dossier où enregistrer les \(compte(chosen.count, "capture"))"
            panel.beginSheetModal(for: window) { [weak self] response in
                guard response == .OK, let url = panel.url else { return }
                self?.export(chosen, to: url, name: nil)
            }
        }
    }

    /// The save panel of 1 animation: MP4 or GIF, with the weight before the export.
    private func saveAnimation(_ item: CaptureItem, in window: NSWindow) {
        let movie = store.fileURL(for: item)
        let choice = AnimationExportChoice(item: item, movie: movie, montage: store.montage(for: item))
        let panel = NSSavePanel()
        let base = (item.fileName as NSString).deletingPathExtension
        panel.nameFieldStringValue = base + "." + choice.format.fileExtension
        panel.allowedContentTypes = [choice.format.contentType]
        panel.canCreateDirectories = true
        panel.appearance = NSAppearance(named: .darkAqua)
        let accessory = NSHostingView(rootView: AnimationExportOptions(choice: choice))
        accessory.setFrameSize(accessory.fittingSize)
        panel.accessoryView = accessory
        choice.onFormatChange = { [weak panel] format in
            guard let panel else { return }
            panel.allowedContentTypes = [format.contentType]
            panel.nameFieldStringValue = Self.withoutMovieExtension(panel.nameFieldStringValue)
                + "." + format.fileExtension
        }
        panel.beginSheetModal(for: window) { [weak self] response in
            choice.stop()
            guard response == .OK, let url = panel.url else { return }
            choice.remember()
            self?.exportAnimation(item, movie: movie, choice: choice, to: url)
        }
    }

    /// Only ".mp4" or ".gif" goes, whatever the case: "demo.v2" and "… 15.17.32" keep their end.
    private static func withoutMovieExtension(_ name: String) -> String {
        let suffix = (name as NSString).pathExtension.lowercased()
        let known = AnimationFormat.allCases.map(\.fileExtension)
        return known.contains(suffix) ? (name as NSString).deletingPathExtension : name
    }

    /// Writes the name confirmed by the panel, which already asked before replacing.
    /// MP4: the recorded movie, or the rendered one once ready. GIF: from the
    /// recorded movie, with the montage the panel estimated.
    private func exportAnimation(_ item: CaptureItem, movie: URL, choice: AnimationExportChoice, to url: URL) {
        let options = choice.gif
        let montage = choice.montage
        guard choice.format == .gif else {
            // Up to 600 MB, maybe to another volume: off the main actor.
            Task {
                guard let movie = await store.editedMovieURL(for: item) else {
                    Log.screenshot.error("export failed: no rendered movie")
                    NSSound.beep()
                    return
                }
                do {
                    try await Task.detached(priority: .userInitiated) {
                        try AnimationExporter.copyMovie(movie, to: url)
                    }.value
                } catch {
                    Log.screenshot.error("export failed: \(error.localizedDescription, privacy: .public)")
                    NSSound.beep()
                }
            }
            return
        }
        exportToken += 1
        let token = exportToken
        exportProgress = 0
        let report: @Sendable (Double) -> Void = { [weak self] value in
            Task { @MainActor in
                guard let self, self.exportToken == token, self.exportTask != nil else { return }
                self.exportProgress = value
            }
        }
        // Closing the window doesn't stop it: the model outlives the window.
        exportTask = Task { [weak self] in
            do {
                // A cancelled estimate ends its encoding first: 2 encoders at once would double the peak.
                await choice.finish()
                try Task.checkCancellation()
                try await AnimationExporter.writeGIF(movie: movie, montage: montage, scale: item.scale,
                                                     options: options, to: url, progress: report)
                Log.screenshot.info("GIF export done")
            } catch is CancellationError {
                Log.screenshot.info("GIF export cancelled")
            } catch {
                Log.screenshot.error("GIF export failed: \(String(describing: error), privacy: .public)")
                NSSound.beep()
            }
            guard let self, self.exportToken == token else { return }
            self.exportTask = nil
            self.exportProgress = nil
        }
    }

    func cancelExport() {
        exportTask?.cancel()
    }

    /// Copies the files, never over an existing one: " 2", " 3" are added instead.
    private func export(_ chosen: [CaptureItem], to folder: URL, name: String?) {
        Task {
            for item in chosen {
                await store.flush(item)
                // An animation: only its movie ready now, never an outdated render.
                let source: URL
                if item.kind == .animation {
                    guard let ready = store.readyMovieURL(for: item) else {
                        Log.screenshot.error("export skipped: no rendered movie")
                        NSSound.beep()
                        continue
                    }
                    source = ready
                } else {
                    source = store.exportURL(for: item)
                }
                let destination = Self.freeURL(folder.appendingPathComponent(name ?? item.fileName))
                do {
                    try FileManager.default.copyItem(at: source, to: destination)
                } catch {
                    Log.screenshot.error("export failed: \(error.localizedDescription, privacy: .public)")
                    NSSound.beep()
                }
            }
        }
    }

    private static func freeURL(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let folder = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let suffix = url.pathExtension.isEmpty ? "" : "." + url.pathExtension
        var n = 2
        while fm.fileExists(atPath: folder.appendingPathComponent("\(base) \(n)\(suffix)").path) { n += 1 }
        return folder.appendingPathComponent("\(base) \(n)\(suffix)")
    }

    /// No confirmation; the neighbour of the first deleted capture is selected.
    func deleteSelection() {
        editor.commitText()
        let chosen = selectedItems
        guard let first = items.firstIndex(where: { selection.contains($0.id) }) else { return }
        let remaining = items.filter { !selection.contains($0.id) }
        let next = remaining.isEmpty ? nil : remaining[min(first, remaining.count - 1)]
        // The movie is let go before its file goes.
        if let playerID, chosen.contains(where: { $0.id == playerID }) { releasePlayer() }
        store.delete(chosen)
        for item in chosen { thumbnails.removeObject(forKey: item.id as NSUUID) }
        selectOnly(next?.id)
    }

    /// Pins them all, or unpins them all when they all are.
    func togglePinSelection() {
        editor.commitText()
        let chosen = selectedItems
        let pin = chosen.contains { !$0.pinned }
        for item in chosen where item.pinned != pin { store.togglePin(item) }
    }

    // MARK: Playback

    func togglePlayback() {
        guard let player else { return }
        if player.rate == 0 { player.play() } else { player.pause() }
    }

    /// Plays the animation in a loop, unless it already plays with the same montage.
    /// An edited one plays its composition. Another animation starts from its start.
    /// The same one with a new montage resumes 1 s before the point the montage editor
    /// changed, else where it was.
    private func loadPlayer(for item: CaptureItem) {
        let montage = store.montage(for: item)
        guard player == nil || playerID != item.id || playerMontage != montage else { return }
        var resume: Double?
        if let duration = item.duration, playerID == item.id {
            let timeline = montage.timeline(duration: duration)
            if let point = resumeMovieTime {
                resume = max(0, (timeline.editedTime(ofMovieTime: point) ?? 0) - Self.resumeLead)
            } else if let player, let old = playerMontage {
                let movieTime = old.timeline(duration: duration).movieTime(ofEditedTime: player.currentTime().seconds)
                resume = timeline.editedTime(ofMovieTime: movieTime)
            }
        }
        resumeMovieTime = nil
        releasePlayer()
        let queue = AVQueuePlayer()
        queue.isMuted = true
        queue.preventsDisplaySleepDuringVideoPlayback = false
        playerID = item.id
        playerMontage = montage
        player = queue
        let url = store.fileURL(for: item)
        guard !montage.isEmpty, let duration = item.duration else {
            looper = AVPlayerLooper(player: queue, templateItem: AVPlayerItem(url: url))
            Self.play(queue, from: resume)
            return
        }
        playerToken += 1
        let token = playerToken
        let timeline = montage.timeline(duration: duration)
        Task { [weak self] in
            do {
                let composition = try await timeline.composition(of: AVURLAsset(url: url))
                // An immutable copy: the player never sees the composition change.
                let asset: AVAsset = composition.copy() as? AVComposition ?? composition
                guard let self, self.playerToken == token, self.player === queue else { return }
                self.looper = AVPlayerLooper(player: queue, templateItem: AVPlayerItem(asset: asset))
                Self.play(queue, from: resume)
            } catch {
                Log.screenshot.error("montage composition failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Seconds of the edited animation shown before the point a montage change resumes from.
    private static let resumeLead = 1.0

    private static func play(_ queue: AVQueuePlayer, from time: Double?) {
        if let time, time > 0, time.isFinite {
            queue.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        queue.play()
    }

    /// A drag in the montage band pauses the player, its end lets it play on.
    private func scrubChanged(_ active: Bool) {
        if active {
            playedBeforeScrub = (player?.rate ?? 0) != 0
            player?.pause()
        } else if playedBeforeScrub {
            playedBeforeScrub = false
            player?.play()
        }
    }

    /// A click in the band: the player shows the frame of this movie time, or the
    /// next kept one when it is in a removed part. After the end, nothing.
    private func seek(toMovieTime time: Double) {
        guard let player, let item = selectedAnimation, item.id == playerID, let duration = item.duration,
              let edited = (playerMontage ?? AnimationMontage()).timeline(duration: duration)
                .editedTime(ofMovieTime: time) else { return }
        player.seek(to: CMTime(seconds: edited, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// On a selection change, a hide, a close, and before the animation is deleted.
    func releasePlayer() {
        player?.pause()
        looper?.disableLooping()
        looper = nil
        playerID = nil
        playerMontage = nil
        playerToken += 1
        if player != nil { player = nil }
    }

    // MARK: Preview

    /// Also points the editor at the single selected capture: a text being
    /// typed on the previous one is validated first.
    private func updatePreview() {
        if let animation = selectedAnimation {
            // No annotations on an animation: the player stands in for the canvas.
            editor.load(nil)
            montageEditor.load(animation)
            previewID = nil
            preview = nil
            previewIsFinal = false
            // Window closed: no player plays unseen. `prepare(selecting:)` makes it on opening.
            // A miniaturized window comes back without `prepare`: it keeps its player.
            if let window, window.isVisible || window.isMiniaturized {
                loadPlayer(for: animation)
            } else {
                releasePlayer()
            }
            return
        }
        releasePlayer()
        montageEditor.load(nil)
        guard selection.count == 1, let item = selectedItems.first else {
            editor.load(nil)
            previewID = nil
            preview = nil
            previewIsFinal = false
            return
        }
        editor.load(item)
        guard item.id != previewID else { return }
        previewID = item.id
        let size = NSSize(width: Double(item.pixelWidth) / item.scale, height: Double(item.pixelHeight) / item.scale)
        // The thumbnail stands in while the full image decodes. It already
        // carries the shapes: the canvas draws them on the full image only.
        preview = thumbnail(for: item).map { Self.resized($0, to: size) }
        previewIsFinal = false
        let url = store.fileURL(for: item)
        Task { [weak self] in
            let image = await Task.detached(priority: .userInitiated) { Self.decode(url) }.value
            guard let self, self.previewID == item.id, let image else { return }
            self.preview = NSImage(cgImage: image, size: size)
            self.previewIsFinal = true
        }
    }

    private static func resized(_ image: NSImage, to size: NSSize) -> NSImage {
        let copy = image.copy() as? NSImage ?? image
        copy.size = size
        return copy
    }

    private nonisolated static func decode(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        return CGImageSourceCreateImageAtIndex(source, 0, options)
    }
}
