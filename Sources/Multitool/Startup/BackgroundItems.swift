import Foundation

/// One record of `sfltool dumpbtm` (Background Task Management), the list
/// behind System Settings → Login Items & Extensions.
struct BTMRecord {
    var uid: Int
    var name: String?
    var developerName: String?
    var teamIdentifier: String?
    /// "legacy agent (0x10008)", "app (0x2)", "login item (0x4)"…
    var type: String?
    /// "[enabled, allowed, visible, notified] (0xb)"
    var disposition: String?
    var flags: String?
    /// "16.io.tailscale.ipn.macsys.login-item-helper" or a label, a path…
    var identifier: String?
    var url: String?
    var bundleIdentifier: String?
    var parentIdentifier: String?
    var executablePath: String?

    var typeName: String {
        (type ?? "").components(separatedBy: " (").first?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
    }

    var isManaged: Bool {
        [type, disposition, flags].contains { $0?.lowercased().contains("managed") == true }
    }

    var isEnabled: Bool {
        guard let disposition = disposition?.lowercased() else { return true }
        return !disposition.contains("disabled")
    }

    /// The path of `URL` when it is a file URL.
    var urlPath: String? {
        guard let url, let parsed = URL(string: url), parsed.isFileURL else { return nil }
        let path = parsed.path
        return path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
    }

    /// The identifier without its numeric type prefix ("16.").
    var bareIdentifier: String? {
        guard let identifier else { return nil }
        if let dot = identifier.firstIndex(of: "."), identifier[..<dot].allSatisfy(\.isNumber), !identifier[..<dot].isEmpty {
            return String(identifier[identifier.index(after: dot)...])
        }
        return identifier
    }

    /// Kinds that stand for something started at login or in the background.
    var isStartupType: Bool {
        let name = typeName
        return ["app", "login item", "agent", "daemon"].contains { name.contains($0) }
            && !name.contains("developer") && !name.contains("curated")
    }
}

enum BackgroundItems {
    /// Parses `sfltool dumpbtm`, keeping the records of `uids` only. Records
    /// start with a line like " #12:", fields are "Key: Value" lines; anything
    /// else is ignored.
    static func parse(_ text: String, uids: Set<Int>) -> [BTMRecord] {
        var records: [BTMRecord] = []
        var currentUID: Int?
        var current: BTMRecord?

        func flush() {
            if let record = current, uids.contains(record.uid) { records.append(record) }
            current = nil
        }

        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Records for UID") {
                flush()
                let rest = line.dropFirst("Records for UID".count).trimmingCharacters(in: .whitespaces)
                currentUID = Int(rest.prefix { $0 == "-" || $0.isNumber })
                continue
            }
            // " #12:" starts a record; "#1: 16.x" inside a record is an embedded item.
            if line.hasPrefix("#"), line.hasSuffix(":"), line.dropFirst().dropLast().allSatisfy(\.isNumber) {
                flush()
                if let currentUID { current = BTMRecord(uid: currentUID) }
                continue
            }
            guard current != nil, let colon = line.range(of: ": ") else { continue }
            let key = line[..<colon.lowerBound]
            let value = String(line[colon.upperBound...]).trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty, value != "(null)" else { continue }
            switch key {
            case "Name": current?.name = value
            case "Developer Name": current?.developerName = value
            case "Team Identifier": current?.teamIdentifier = value
            case "Type": current?.type = value
            case "Disposition": current?.disposition = value
            case "Flags": current?.flags = value
            case "Identifier": current?.identifier = value
            case "URL": current?.url = value
            case "Bundle Identifier": current?.bundleIdentifier = value
            case "Parent Identifier": current?.parentIdentifier = value
            case "Executable Path": current?.executablePath = value
            default: break
            }
        }
        flush()
        return records
    }
}
