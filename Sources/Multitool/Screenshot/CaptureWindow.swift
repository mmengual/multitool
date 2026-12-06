import AppKit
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
        if created { shared.model.editor.commitText() }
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
        // The text being typed is kept, the undo history starts over.
        model.editor.reset()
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
    /// The annotations of the single selected capture.
    let editor = AnnotationEditor()
    /// The capture the arrows move from, and the end a ⇧ extension starts from.
    private(set) var cursor: UUID?
    private var anchor: UUID?
    private var previewID: UUID?

    var onClose: () -> Void = {}
    weak var window: NSWindow?

    private let store = CaptureStore.shared
    private let thumbnails = NSCache<NSUUID, NSImage>()
    private var cancellables: Set<AnyCancellable> = []

    init() {
        store.$items
            .sink { [weak self] items in self?.storeChanged(items) }
            .store(in: &cancellables)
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

    /// The annotated file when there is one, else the original.
    func exportURL(for item: CaptureItem) -> URL { store.exportURL(for: item) }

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
        // After a close, the selection is the same but the editor was reset.
        editor.load(selection.count == 1 ? selectedItems.first : nil)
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
    func copySelectionAndClose() {
        editor.commitText()
        let chosen = selectedItems
        guard !chosen.isEmpty else { return }
        Task {
            for item in chosen { await store.flush(item) }
            copy(chosen)
            onClose()
        }
    }

    private func copy(_ chosen: [CaptureItem]) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if chosen.count == 1 {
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
        if chosen.count == 1 {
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

    /// Copies the files, never over an existing one: " 2", " 3" are added instead.
    private func export(_ chosen: [CaptureItem], to folder: URL, name: String?) {
        Task {
            for item in chosen {
                await store.flush(item)
                let destination = Self.freeURL(folder.appendingPathComponent(name ?? item.fileName))
                do {
                    try FileManager.default.copyItem(at: store.exportURL(for: item), to: destination)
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

    // MARK: Preview

    /// Also points the editor at the single selected capture: a text being
    /// typed on the previous one is validated first.
    private func updatePreview() {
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
