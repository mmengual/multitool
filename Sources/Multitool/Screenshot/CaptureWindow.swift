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

    private override init() {
        super.init()
        model.onClose = { [weak self] in self?.close() }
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
    /// leave and come back at each capture of a series.
    func hide() {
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
        DockPresence.windowClosed(.captures)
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
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let cmd = flags.contains(.command)
        switch event.keyCode {
        case 125: model.move(1, extending: flags.contains(.shift)); return true    // ↓
        case 126: model.move(-1, extending: flags.contains(.shift)); return true   // ↑
        case 53: close(); return true                                              // ⎋
        case 51 where cmd: model.deleteSelection(); return true                    // ⌘⌫
        default: break
        }
        guard cmd, let chars = event.charactersIgnoringModifiers?.lowercased() else { return false }
        switch chars {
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

    func fileURL(for item: CaptureItem) -> URL { store.fileURL(for: item) }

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
    func copySelectionAndClose() {
        let chosen = selectedItems
        guard !chosen.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if chosen.count == 1 {
            let url = store.fileURL(for: chosen[0])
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
            pasteboard.writeObjects(chosen.map { store.fileURL(for: $0) as NSURL })
        }
        onClose()
    }

    /// 1 capture: a save panel. Several: a folder to save them in.
    func saveSelection() {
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
        for item in chosen {
            let destination = Self.freeURL(folder.appendingPathComponent(name ?? item.fileName))
            do {
                try FileManager.default.copyItem(at: store.fileURL(for: item), to: destination)
            } catch {
                Log.screenshot.error("export failed: \(error.localizedDescription, privacy: .public)")
                NSSound.beep()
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
        let chosen = selectedItems
        let pin = chosen.contains { !$0.pinned }
        for item in chosen where item.pinned != pin { store.togglePin(item) }
    }

    // MARK: Preview

    private func updatePreview() {
        guard selection.count == 1, let item = selectedItems.first else {
            previewID = nil
            preview = nil
            return
        }
        guard item.id != previewID else { return }
        previewID = item.id
        let size = NSSize(width: Double(item.pixelWidth) / item.scale, height: Double(item.pixelHeight) / item.scale)
        // The thumbnail stands in while the full image decodes.
        preview = thumbnail(for: item).map { Self.resized($0, to: size) }
        let url = store.fileURL(for: item)
        Task { [weak self] in
            let image = await Task.detached(priority: .userInitiated) { Self.decode(url) }.value
            guard let self, self.previewID == item.id, let image else { return }
            self.preview = NSImage(cgImage: image, size: size)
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
