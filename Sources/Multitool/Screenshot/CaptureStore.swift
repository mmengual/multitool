import AppKit
import Combine
import ImageIO
import UniformTypeIdentifiers

/// One capture of the gallery.
struct CaptureItem: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case image, animation }   // animation: lot 3
    let id: UUID
    var kind: Kind
    var createdAt: Date
    var fileName: String        // "Capture 2026-12-06 à 15.17.32.png"
    var pixelWidth: Int
    var pixelHeight: Int
    var scale: Double           // 2 on a Retina display
    /// The whole capture folder, thumbnail included: what retention counts.
    var byteSize: Int64
    var pinned: Bool
}

/// The gallery, in ~/Library/Application Support/Multitool/Captures: an index
/// and one folder per capture holding the image and its thumbnail.
@MainActor
final class CaptureStore: ObservableObject {
    static let shared = CaptureStore()
    /// Lets the module save on quit without loading the gallery when it is off.
    private(set) static var isLoaded = false

    @Published private(set) var items: [CaptureItem] = []   // newest first

    private let directory = AppInfo.supportDirectory("Captures")
    private var indexURL: URL { directory.appendingPathComponent("index.json") }
    /// Names handed out to captures still being encoded, so 2 in a row stay distinct.
    private var reservedNames: Set<String> = []
    private var saveWork: DispatchWorkItem?
    private var cancellables: Set<AnyCancellable> = []
    /// Index entries this version can't read (a future `Kind`, say): written back
    /// as they are, and their folders left alone.
    private var foreignEntries: [Any] = []
    private var foreignIDs: Set<UUID> = []
    /// Set when the whole index was unreadable: pins are lost, so nothing is
    /// deleted by age or size until the next launch.
    private var pruneSuspended = false

    private nonisolated static let thumbnailName = "thumb.png"
    /// Files of a capture folder that are not the capture itself (edits.json: lot 2).
    private nonisolated static let sideFiles: Set<String> = [thumbnailName, "edits.json"]
    private nonisolated static let thumbnailMaxPixels = 320

    private init() {
        Self.isLoaded = true
        load()
        let s = Settings.shared
        s.$screenshotRetentionDays.combineLatest(s.$screenshotMaxGigabytes)
            .dropFirst()
            .sink { [weak self] _, _ in DispatchQueue.main.async { self?.prune() } }
            .store(in: &cancellables)
    }

    func fileURL(for item: CaptureItem) -> URL {
        folderURL(item.id).appendingPathComponent(item.fileName)
    }

    func thumbnailURL(for item: CaptureItem) -> URL {
        folderURL(item.id).appendingPathComponent(Self.thumbnailName)
    }

    private func folderURL(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    // MARK: Adding

    /// Encodes the PNG and its thumbnail off the main thread: on a 5K display
    /// it takes close to a second.
    func add(image: CGImage, scale: Double) async -> CaptureItem? {
        let id = UUID()
        let date = Date()
        let fileName = uniqueFileName(for: date)
        reservedNames.insert(fileName)
        defer { reservedNames.remove(fileName) }
        let folder = folderURL(id)

        let written = await Task.detached(priority: .userInitiated) {
            Result { try Self.write(image, scale: scale, to: folder, fileName: fileName) }
        }.value
        switch written {
        case .failure(let error):
            Log.screenshot.error("capture write failed: \(error.localizedDescription, privacy: .public)")
            try? FileManager.default.removeItem(at: folder)
            return nil
        case .success(let byteSize):
            let item = CaptureItem(id: id, kind: .image, createdAt: date, fileName: fileName,
                                   pixelWidth: image.width, pixelHeight: image.height,
                                   scale: scale, byteSize: byteSize, pinned: false)
            items.insert(item, at: 0)
            prune()
            scheduleSave()
            return item
        }
    }

    /// "Capture 2026-12-06 à 15.17.32.png", then "… 15.17.32 2.png" within the same second.
    private func uniqueFileName(for date: Date) -> String {
        let base = "Capture " + Self.nameFormatter.string(from: date)
        let taken = Set(items.map(\.fileName)).union(reservedNames)
        var name = base + ".png"
        var n = 2
        while taken.contains(name) {
            name = "\(base) \(n).png"
            n += 1
        }
        return name
    }

    private static let nameFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'à' HH.mm.ss"
        return f
    }()

    /// Writes the folder, the PNG and the thumbnail. Returns the folder's size.
    private nonisolated static func write(_ image: CGImage, scale: Double, to folder: URL,
                                          fileName: String) throws -> Int64 {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        // The resolution makes a Retina capture paste at its size in points.
        let dpi = 72 * scale
        let properties: [CFString: Any] = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi]
        let png = try encodePNG(image, properties: properties)
        let fileURL = folder.appendingPathComponent(fileName)
        try png.write(to: fileURL, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        try writeThumbnail(from: png, to: folder.appendingPathComponent(thumbnailName))
        return folderSize(folder)
    }

    private nonisolated static func encodePNG(_ image: CGImage, properties: [CFString: Any]) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw CaptureError.failed("PNG encoder unavailable") }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CaptureError.failed("PNG encoding failed") }
        return data as Data
    }

    private nonisolated static func writeThumbnail(from png: Data, to url: URL) throws {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: thumbnailMaxPixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw CaptureError.failed("thumbnail failed") }
        try encodePNG(thumbnail, properties: [:]).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private nonisolated static func folderSize(_ folder: URL) -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(Int64(0)) { total, url in
            total + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
    }

    // MARK: Editing

    func togglePin(_ item: CaptureItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index].pinned.toggle()
        scheduleSave()
    }

    func delete(_ removed: [CaptureItem]) {
        let ids = Set(removed.map(\.id))
        guard !ids.isEmpty else { return }
        items.removeAll { ids.contains($0.id) }
        removeFolders(ids)
        scheduleSave()
    }

    // MARK: Retention

    /// Drops unpinned captures older than the retention, then the oldest ones
    /// while the gallery is over its size limit. The newest capture is never
    /// dropped for size: it is the one the window is about to show.
    func prune() {
        guard !pruneSuspended else { return }
        let s = Settings.shared
        var kept = items
        var removed: Set<UUID> = []
        if s.screenshotRetentionDays > 0 {
            let cutoff = Date().addingTimeInterval(-Double(s.screenshotRetentionDays) * 86_400)
            for item in kept where !item.pinned && item.createdAt < cutoff { removed.insert(item.id) }
            kept.removeAll { removed.contains($0.id) }
        }
        if s.screenshotMaxGigabytes > 0 {
            // Binary gigabytes, like `Format.bytes` shows the gallery's size.
            let limit = Int64(s.screenshotMaxGigabytes) * 1_073_741_824
            var total = kept.reduce(Int64(0)) { $0 + $1.byteSize }
            while total > limit, let index = kept.lastIndex(where: { !$0.pinned }), index > 0 {
                total -= kept[index].byteSize
                removed.insert(kept.remove(at: index).id)
            }
        }
        guard !removed.isEmpty else { return }
        items = kept
        removeFolders(removed)
        scheduleSave()
        Log.screenshot.info("pruned \(removed.count) capture(s)")
    }

    private func removeFolders(_ ids: Set<UUID>) {
        for id in ids { try? FileManager.default.removeItem(at: folderURL(id)) }
    }

    // MARK: Persistence

    /// Reads the index and matches it with the folders on disk: the index is
    /// saved with a delay, so a crash can leave folders without an entry.
    private func load() {
        var indexed: [CaptureItem] = []
        if let data = try? Data(contentsOf: indexURL) {
            if let entries = try? JSONSerialization.jsonObject(with: data) as? [Any] {
                // Entry by entry: one unreadable entry doesn't cost the others their pins.
                let decoder = JSONDecoder()
                for entry in entries {
                    if let raw = try? JSONSerialization.data(withJSONObject: entry),
                       let item = try? decoder.decode(CaptureItem.self, from: raw) {
                        indexed.append(item)
                    } else {
                        foreignEntries.append(entry)
                        if let id = ((entry as? [String: Any])?["id"] as? String).flatMap(UUID.init(uuidString:)) {
                            foreignIDs.insert(id)
                        }
                    }
                }
                if !foreignEntries.isEmpty {
                    Log.screenshot.info("\(self.foreignEntries.count) index entry(ies) not understood, kept as they are")
                }
            } else {
                keepBrokenIndex()
            }
        }

        let fm = FileManager.default
        var folders: [UUID: URL] = [:]
        let entries = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for url in entries where (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            if let id = UUID(uuidString: url.lastPathComponent) { folders[id] = url }
        }

        var result: [CaptureItem] = []
        var changed = false
        for item in indexed {
            if folders[item.id] != nil, fm.fileExists(atPath: fileURL(for: item).path) {
                result.append(item)
                folders[item.id] = nil
            } else {
                changed = true
            }
        }
        for (id, folder) in folders where !foreignIDs.contains(id) {
            changed = true
            switch Self.recover(id: id, folder: folder) {
            case .recovered(let item):
                result.append(item)
            case .noCaptureFile:
                // What an interrupted write leaves behind.
                try? fm.removeItem(at: folder)
            case .unreadable(let name):
                Log.screenshot.error("capture folder \(id.uuidString, privacy: .public) left aside: \(name, privacy: .public) is not a readable image")
            }
        }
        result.sort { $0.createdAt > $1.createdAt }
        items = result
        if changed {
            Log.screenshot.info("index matched with the folders: \(result.count) capture(s)")
            scheduleSave()
        }
    }

    /// An unreadable index is copied to index.json.bak before the rebuild.
    private func keepBrokenIndex() {
        pruneSuspended = true
        let backup = directory.appendingPathComponent("index.json.bak")
        let fm = FileManager.default
        try? fm.removeItem(at: backup)
        do {
            try fm.copyItem(at: indexURL, to: backup)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
        } catch {
            Log.screenshot.error("index backup failed: \(error.localizedDescription, privacy: .public)")
        }
        Log.screenshot.error("index unreadable: copied to index.json.bak, rebuilt from the folders, no pruning until next launch")
    }

    private enum Recovery {
        case recovered(CaptureItem)
        case noCaptureFile
        case unreadable(String)
    }

    /// Rebuilds the entry of a folder the index doesn't know. The capture file
    /// is the first PNG by name, else the first other file by name.
    private static func recover(id: UUID, folder: URL) -> Recovery {
        let fm = FileManager.default
        let candidates = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { !sideFiles.contains($0) && !$0.hasPrefix(".") }
            .sorted()
        guard let name = candidates.first(where: { $0.lowercased().hasSuffix(".png") }) ?? candidates.first
        else { return .noCaptureFile }
        let url = folder.appendingPathComponent(name)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return .unreadable(name) }
        let dpi = properties[kCGImagePropertyDPIWidth] as? Double ?? 72
        let attributes = try? fm.attributesOfItem(atPath: url.path)
        let date = attributes?[.creationDate] as? Date ?? attributes?[.modificationDate] as? Date ?? Date()
        let thumbnail = folder.appendingPathComponent(thumbnailName)
        if !fm.fileExists(atPath: thumbnail.path), let png = fm.contents(atPath: url.path) {
            try? writeThumbnail(from: png, to: thumbnail)
        }
        return .recovered(CaptureItem(id: id, kind: .image, createdAt: date, fileName: name,
                                      pixelWidth: width, pixelHeight: height, scale: max(1, dpi / 72),
                                      byteSize: folderSize(folder), pinned: false))
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    func saveNow() {
        saveWork?.cancel()
        saveWork = nil
        do {
            var data = try JSONEncoder().encode(items)
            if !foreignEntries.isEmpty, let known = try JSONSerialization.jsonObject(with: data) as? [Any] {
                data = try JSONSerialization.data(withJSONObject: known + foreignEntries)
            }
            try data.write(to: indexURL, options: [.atomic])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: indexURL.path)
        } catch {
            Log.screenshot.error("index save failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
