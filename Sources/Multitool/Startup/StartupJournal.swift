import Foundation

/// What Multitool switched off, so it can be shown and switched back on
/// (~/Library/Application Support/Multitool/startup-journal.json). An entry is
/// removed when the item is re-enabled.
struct StartupJournalEntry: Codable, Equatable {
    let date: Date
    let kind: StartupKind
    /// launchd label, or the login item's path.
    let key: String
    let name: String
    /// Login item option "hidden", to recreate it identically.
    let hidden: Bool?
    /// State before the change: "chargé", "non chargé", "présent".
    let previousState: String
    let plistPath: String?
    let appPath: String?
}

/// Reads and writes the journal. Used from the engine's serial queue only.
final class StartupJournal: @unchecked Sendable {
    static let fileURL: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support")
        return support.appendingPathComponent("Multitool/startup-journal.json")
    }()

    private(set) var entries: [StartupJournalEntry] = []
    /// The file exists but could not be decoded. Writing is then refused:
    /// removed login items are recorded nowhere else.
    private(set) var unreadable: String?

    struct Unreadable: LocalizedError {
        let reason: String
        var errorDescription: String? {
            "le journal \(StartupJournal.fileURL.path) est illisible (\(reason)). Multitool ne l'écrase pas : corrigez-le ou déplacez-le, puis réessayez."
        }
    }

    init() { load() }

    func load() {
        unreadable = nil
        guard FileManager.default.fileExists(atPath: Self.fileURL.path) else { entries = []; return }
        do {
            let data = try Data(contentsOf: Self.fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            entries = try decoder.decode([StartupJournalEntry].self, from: data)
        } catch {
            entries = []
            unreadable = error.localizedDescription
            Log.startup.error("journal unreadable: \(error.localizedDescription, privacy: .public)")
        }
    }

    func entry(kind: StartupKind, key: String) -> StartupJournalEntry? {
        entries.first { $0.key == key && Self.sameDomain($0.kind, kind) }
    }

    func record(_ entry: StartupJournalEntry) throws {
        entries.removeAll { $0.key == entry.key && Self.sameDomain($0.kind, entry.kind) }
        entries.append(entry)
        try save()
    }

    func remove(kind: StartupKind, key: String) throws {
        let before = entries.count
        entries.removeAll { $0.key == key && Self.sameDomain($0.kind, kind) }
        if entries.count != before { try save() }
    }

    private func save() throws {
        if let unreadable { throw Unreadable(reason: unreadable) }
        let folder = Self.fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(entries).write(to: Self.fileURL, options: .atomic)
    }

    /// Login items are keyed by path, every launchd kind by label.
    private static func sameDomain(_ a: StartupKind, _ b: StartupKind) -> Bool {
        (a == .loginItem) == (b == .loginItem)
    }
}
