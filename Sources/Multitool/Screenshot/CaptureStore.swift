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
    /// Seconds, animations only. Optional: older indexes don't have it.
    var duration: Double? = nil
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
    /// Movies being recorded. Not a UUID: the index matching never takes it for a capture.
    private var recordingDirectory: URL { directory.appendingPathComponent(".recording", isDirectory: true) }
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
    /// The pending flatten of each annotated capture. A newer edit or a deletion
    /// changes the token, and the outdated render is dropped.
    private var renders: [UUID: (token: Int, task: Task<Void, Never>)] = [:]
    private var renderToken = 0

    private nonisolated static let thumbnailName = "thumb.png"
    private nonisolated static let editsName = "edits.json"
    /// An edits.json that could not be read, kept aside before the next edit overwrites it.
    private nonisolated static let editsBackupName = "edits.json.bak"
    /// Holds the flattened file under the capture's name: a subfolder, so it is
    /// never taken for the original.
    private nonisolated static let renderedName = "rendered"
    /// Entries of a capture folder that are not the capture itself.
    private nonisolated static let sideFiles: Set<String> = [thumbnailName, editsName, editsBackupName, renderedName]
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
        let fileName = uniqueFileName(prefix: "Capture", extension: "png", for: date)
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

    /// A free path in Captures/.recording/ for the recorder. Creates the folder (0700).
    func newRecordingURL() -> URL {
        try? FileManager.default.createDirectory(at: recordingDirectory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return recordingDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
    }

    /// Moves the finished movie into its capture folder, writes the thumbnail, adds the item.
    /// Removes the movie when it can't be added.
    func add(movie: RecordedMovie) async -> CaptureItem? {
        let id = UUID()
        let date = Date()
        let fileName = uniqueFileName(prefix: "Enregistrement", extension: "mp4", for: date)
        reservedNames.insert(fileName)
        defer { reservedNames.remove(fileName) }
        let folder = folderURL(id)
        let fileURL = folder.appendingPathComponent(fileName)
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            // Same volume: a rename, instant even for a long recording.
            try fm.moveItem(at: movie.url, to: fileURL)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            Log.screenshot.error("recording move failed: \(error.localizedDescription, privacy: .public)")
            try? fm.removeItem(at: folder)
            try? fm.removeItem(at: movie.url)
            return nil
        }
        // A missing thumbnail costs the recording nothing: the gallery shows it without a preview.
        await Self.writeMovieThumbnail(movie: fileURL, to: folder.appendingPathComponent(Self.thumbnailName))
        guard fm.fileExists(atPath: fileURL.path) else { return nil }
        let item = CaptureItem(id: id, kind: .animation, createdAt: date, fileName: fileName,
                               pixelWidth: movie.pixelWidth, pixelHeight: movie.pixelHeight,
                               scale: movie.scale, byteSize: Self.folderSize(folder), pinned: false,
                               duration: movie.duration)
        items.insert(item, at: 0)
        prune()
        scheduleSave()
        return item
    }

    private nonisolated static func writeMovieThumbnail(movie: URL, to url: URL) async {
        do {
            let png = try await AnimationExporter.thumbnail(movie: movie, maxPixels: thumbnailMaxPixels)
            try png.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            Log.screenshot.error("recording thumbnail failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// "Capture 2026-12-06 à 15.17.32.png", then "… 15.17.32 2.png" within the same second.
    private func uniqueFileName(prefix: String, extension ext: String, for date: Date) -> String {
        let base = prefix + " " + Self.nameFormatter.string(from: date)
        let taken = Set(items.map(\.fileName)).union(reservedNames)
        var name = "\(base).\(ext)"
        var n = 2
        while taken.contains(name) {
            name = "\(base) \(n).\(ext)"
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
        try thumbnailPNG(from: png).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private nonisolated static func thumbnailPNG(from png: Data) throws -> Data {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: thumbnailMaxPixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw CaptureError.failed("thumbnail failed") }
        return try encodePNG(thumbnail, properties: [:])
    }

    /// Subfolders included: the flattened file counts too.
    private nonisolated static func folderSize(_ folder: URL) -> Int64 {
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys)
        else { return 0 }
        var total: Int64 = 0
        for case let url as URL in files {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isRegularFile == true { total += Int64(values?.fileSize ?? 0) }
        }
        return total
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
        for id in ids {
            cancelRender(id)
            try? FileManager.default.removeItem(at: folderURL(id))
        }
    }

    // MARK: Persistence

    /// Reads the index and matches it with the folders on disk: the index is
    /// saved with a delay, so a crash can leave folders without an entry.
    private func load() {
        // What a quit or a crash during a recording leaves: a file without its end, unreadable.
        try? FileManager.default.removeItem(at: recordingDirectory)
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
        /// Animations indexed by the 0.9.0, which didn't know `duration`.
        var undated: [UUID] = []
        for var item in indexed {
            if folders[item.id] != nil, fm.fileExists(atPath: fileURL(for: item).path) {
                if Self.removeOrphanRender(in: folderURL(item.id)) {
                    item.byteSize = Self.folderSize(folderURL(item.id))
                    changed = true
                }
                if item.kind == .animation, item.duration == nil { undated.append(item.id) }
                result.append(item)
                folders[item.id] = nil
            } else {
                changed = true
            }
        }
        var movies: [(id: UUID, folder: URL, name: String)] = []
        for (id, folder) in folders where !foreignIDs.contains(id) {
            changed = true
            switch Self.recover(id: id, folder: folder) {
            case .recovered(let item):
                result.append(item)
            case .movie(let name):
                movies.append((id, folder, name))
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
        readMovies(orphans: movies, undated: undated)
    }

    /// Movies are read by AVFoundation's async API, after the load: the
    /// orphan ones are inserted at their place by date, the undated ones get their duration.
    private func readMovies(orphans: [(id: UUID, folder: URL, name: String)], undated: [UUID]) {
        guard !orphans.isEmpty || !undated.isEmpty else { return }
        // A movie has no resolution written in it: the main screen's is the best guess.
        let scale = Double(NSScreen.main?.backingScaleFactor ?? 2)
        Task { [weak self] in
            let fm = FileManager.default
            var changed = false
            for orphan in orphans {
                let url = orphan.folder.appendingPathComponent(orphan.name)
                guard let info = await MovieInfo.read(url) else {
                    Log.screenshot.error("capture folder \(orphan.id.uuidString, privacy: .public) left aside: \(orphan.name, privacy: .public) is not a readable movie")
                    continue
                }
                let thumbnail = orphan.folder.appendingPathComponent(Self.thumbnailName)
                if !fm.fileExists(atPath: thumbnail.path) { await Self.writeMovieThumbnail(movie: url, to: thumbnail) }
                // Deleted in the meantime, or already there: nothing to insert.
                guard let self, fm.fileExists(atPath: url.path),
                      !self.items.contains(where: { $0.id == orphan.id }) else { continue }
                let attributes = try? fm.attributesOfItem(atPath: url.path)
                let date = attributes?[.creationDate] as? Date ?? attributes?[.modificationDate] as? Date ?? Date()
                let item = CaptureItem(id: orphan.id, kind: .animation, createdAt: date, fileName: orphan.name,
                                       pixelWidth: info.pixelWidth, pixelHeight: info.pixelHeight, scale: scale,
                                       byteSize: Self.folderSize(orphan.folder), pinned: false,
                                       duration: info.duration)
                let index = self.items.firstIndex { $0.createdAt < date } ?? self.items.count
                self.items.insert(item, at: index)
                changed = true
            }
            for id in undated {
                guard let self, let item = self.items.first(where: { $0.id == id }) else { continue }
                let url = self.fileURL(for: item)
                let folder = self.folderURL(id)
                guard let info = await MovieInfo.read(url) else {
                    Log.screenshot.error("capture \(id.uuidString, privacy: .public): \(item.fileName, privacy: .public) is not a readable movie")
                    continue
                }
                let thumbnail = folder.appendingPathComponent(Self.thumbnailName)
                if !fm.fileExists(atPath: thumbnail.path) { await Self.writeMovieThumbnail(movie: url, to: thumbnail) }
                guard let index = self.items.firstIndex(where: { $0.id == id }) else { continue }
                self.items[index].duration = info.duration
                self.items[index].byteSize = Self.folderSize(folder)
                changed = true
            }
            if changed, let self {
                Log.screenshot.info("movies read: \(orphans.count) orphan(s), \(undated.count) without duration")
                self.scheduleSave()
            }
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
        /// An MP4: read afterwards by `readMovies`, never classed unreadable here.
        case movie(String)
        case noCaptureFile
        case unreadable(String)
    }

    /// A flattened file without its edits.json: what an interrupted revert leaves.
    private static func removeOrphanRender(in folder: URL) -> Bool {
        let fm = FileManager.default
        let rendered = folder.appendingPathComponent(renderedName, isDirectory: true)
        guard fm.fileExists(atPath: rendered.path),
              !fm.fileExists(atPath: folder.appendingPathComponent(editsName).path) else { return false }
        try? fm.removeItem(at: rendered)
        return true
    }

    /// Rebuilds the entry of a folder the index doesn't know. The capture file
    /// is the first PNG by name, else the first other file by name, never in a subfolder.
    private static func recover(id: UUID, folder: URL) -> Recovery {
        let fm = FileManager.default
        _ = removeOrphanRender(in: folder)
        let candidates = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { name in
                var isDirectory: ObjCBool = false
                fm.fileExists(atPath: folder.appendingPathComponent(name).path, isDirectory: &isDirectory)
                return !sideFiles.contains(name) && !name.hasPrefix(".") && !isDirectory.boolValue
            }
            .sorted()
        guard let name = candidates.first(where: { $0.lowercased().hasSuffix(".png") }) ?? candidates.first
        else { return .noCaptureFile }
        if name.lowercased().hasSuffix(".mp4") { return .movie(name) }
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

// MARK: - Annotations

extension CaptureStore {
    private func editsURL(_ id: UUID) -> URL {
        folderURL(id).appendingPathComponent(Self.editsName)
    }

    private func renderedFolderURL(_ id: UUID) -> URL {
        folderURL(id).appendingPathComponent(Self.renderedName, isDirectory: true)
    }

    private func renderedURL(for item: CaptureItem) -> URL {
        renderedFolderURL(item.id).appendingPathComponent(item.fileName)
    }

    private enum StoredEdits {
        case none
        case readable(CaptureEdits)
        /// Broken JSON or an unknown overall structure: unknown shapes alone don't count.
        case unreadable
    }

    private func storedEdits(_ id: UUID) -> StoredEdits {
        let url = editsURL(id)
        guard FileManager.default.fileExists(atPath: url.path) else { return .none }
        guard let data = try? Data(contentsOf: url),
              let edits = try? JSONDecoder().decode(CaptureEdits.self, from: data) else { return .unreadable }
        return .readable(edits)
    }

    /// Empty when no edits.json, or when it can't be read. Always empty for an animation.
    func edits(for item: CaptureItem) -> CaptureEdits {
        guard item.kind == .image else { return CaptureEdits() }
        switch storedEdits(item.id) {
        case .readable(let edits):
            return edits
        case .unreadable:
            Log.screenshot.error("edits.json of \(item.id.uuidString, privacy: .public) unreadable: shown without annotations")
            return CaptureEdits()
        case .none:
            return CaptureEdits()
        }
    }

    /// Writes edits.json now, then flattens and refreshes the thumbnail off the main thread.
    /// Empty edits remove edits.json and rendered/, and the thumbnail is made
    /// again from the original at once: the capture is its original again.
    /// An unreadable edits.json is copied to edits.json.bak before it is overwritten.
    /// An animation has no annotations: nothing is written.
    func setEdits(_ edits: CaptureEdits, for item: CaptureItem) {
        guard let current = items.first(where: { $0.id == item.id }), current.kind == .image else { return }
        let fm = FileManager.default
        guard fm.fileExists(atPath: folderURL(item.id).path) else { return }
        if case .unreadable = storedEdits(item.id), !backUpEdits(item.id) { return }
        if edits.isEmpty {
            cancelRender(item.id)
            try? fm.removeItem(at: editsURL(item.id))
            try? fm.removeItem(at: renderedFolderURL(item.id))
            do {
                guard let original = fm.contents(atPath: fileURL(for: current).path)
                else { throw CaptureError.failed("original unreadable") }
                _ = storeRender(item.id, (nil, try Self.thumbnailPNG(from: original)))
            } catch {
                Log.screenshot.error("thumbnail refresh failed: \(error.localizedDescription, privacy: .public)")
            }
            return
        }
        do {
            let url = editsURL(item.id)
            try JSONEncoder().encode(edits).write(to: url, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            Log.screenshot.error("edits save failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        scheduleRender(current, edits: edits)
    }

    /// Keeps the unreadable edits.json aside, replacing an older copy.
    /// false: the copy failed, and nothing is overwritten.
    private func backUpEdits(_ id: UUID) -> Bool {
        let fm = FileManager.default
        let backup = folderURL(id).appendingPathComponent(Self.editsBackupName)
        do {
            if fm.fileExists(atPath: backup.path) { try fm.removeItem(at: backup) }
            try fm.copyItem(at: editsURL(id), to: backup)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
            Log.screenshot.info("unreadable edits.json of \(id.uuidString, privacy: .public) kept as edits.json.bak")
            return true
        } catch {
            Log.screenshot.error("edits backup failed, edits not saved: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// On quit: the renders still waiting are written now. Should one fail,
    /// edits.json is already on disk and the next `exportURL` renders again.
    func writePendingRenders() {
        for id in Array(renders.keys) {
            cancelRender(id)
            if let item = items.first(where: { $0.id == id }) { _ = exportURL(for: item) }
        }
    }

    /// Waits for the pending flatten of this capture, if any, without its delay.
    func flush(_ item: CaptureItem) async {
        while let pending = renders[item.id] {
            // Cancelling ends the wait: the render starts at once.
            pending.task.cancel()
            await pending.task.value
            if renders[item.id]?.token == pending.token { renders[item.id] = nil }
        }
    }

    /// The file to copy, drag or export: the flattened file when the capture has
    /// annotations, else the original. Never a missing or outdated file: it is
    /// rendered here when needed, and the original is the fallback.
    func exportURL(for item: CaptureItem) -> URL {
        let original = fileURL(for: item)
        // An animation is never flattened: its edits.json isn't even read.
        guard item.kind == .image else { return original }
        let edits: CaptureEdits
        switch storedEdits(item.id) {
        case .none:
            return original
        case .unreadable:
            // Neither a render nor a thumbnail: the original as it is.
            Log.screenshot.error("edits.json of \(item.id.uuidString, privacy: .public) unreadable: original handed out")
            return original
        case .readable(let readable):
            guard !readable.isEmpty else { return original }
            edits = readable
        }
        let rendered = renderedURL(for: item)
        if let renderedDate = Self.modificationDate(rendered),
           let editsDate = Self.modificationDate(editsURL(item.id)), renderedDate >= editsDate {
            return rendered
        }
        do {
            let files = try Self.render(original: original, scale: item.scale, edits: edits)
            guard files.png != nil, storeRender(item.id, files),
                  FileManager.default.fileExists(atPath: rendered.path) else { return original }
            return rendered
        } catch {
            Log.screenshot.error("flatten failed, original handed out: \(error.localizedDescription, privacy: .public)")
            return original
        }
    }

    // MARK: Rendering

    /// Several edits within 0.3 s give one render.
    private func scheduleRender(_ item: CaptureItem, edits: CaptureEdits) {
        // Woken up, the previous render sees its token is outdated and stops.
        renders[item.id]?.task.cancel()
        renderToken += 1
        let token = renderToken
        let id = item.id
        let original = fileURL(for: item)
        let scale = item.scale
        let task = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let self, self.renders[id]?.token == token else { return }
            let result = await Task.detached(priority: .userInitiated) {
                Result { try Self.render(original: original, scale: scale, edits: edits) }
            }.value
            guard self.renders[id]?.token == token else { return }
            self.renders[id] = nil
            switch result {
            case .success(let files): _ = self.storeRender(id, files)
            case .failure(let error):
                Log.screenshot.error("flatten failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        renders[id] = (token, task)
    }

    private func cancelRender(_ id: UUID) {
        renders[id]?.task.cancel()
        renders[id] = nil
    }

    /// The flattened PNG (nil for empty edits) and the thumbnail.
    private nonisolated static func render(original: URL, scale: Double,
                                           edits: CaptureEdits) throws -> (png: Data?, thumbnail: Data) {
        guard let data = FileManager.default.contents(atPath: original.path)
        else { throw CaptureError.failed("original unreadable") }
        if edits.isEmpty { return (nil, try thumbnailPNG(from: data)) }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let flat = AnnotationRenderer.flatten(image, scale: scale, edits: edits)
        else { throw CaptureError.failed("flatten failed") }
        let dpi = 72 * scale
        let png = try encodePNG(flat, properties: [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi])
        return (png, try thumbnailPNG(from: png))
    }

    /// Writes a render if the capture is still there, without ever recreating
    /// its folder, then updates its size.
    private func storeRender(_ id: UUID, _ files: (png: Data?, thumbnail: Data)) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
        let item = items[index]
        let fm = FileManager.default
        let folder = folderURL(id)
        guard fm.fileExists(atPath: folder.path) else { return false }
        do {
            if let png = files.png {
                let renderedFolder = renderedFolderURL(id)
                if !fm.fileExists(atPath: renderedFolder.path) {
                    try fm.createDirectory(at: renderedFolder, withIntermediateDirectories: false,
                                           attributes: [.posixPermissions: 0o700])
                }
                let url = renderedURL(for: item)
                try png.write(to: url, options: .atomic)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
            let thumbnail = thumbnailURL(for: item)
            try files.thumbnail.write(to: thumbnail, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: thumbnail.path)
        } catch {
            Log.screenshot.error("render write failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
        // Replacing the element tells the window to drop its cached thumbnail.
        items[index].byteSize = Self.folderSize(folder)
        scheduleSave()
        return true
    }

    private nonisolated static func modificationDate(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
}
