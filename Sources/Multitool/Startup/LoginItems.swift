import Foundation

/// Login items ("Ouvrir à l'ouverture de session"), read and changed through
/// System Events. macOS asks once for the Automation permission.
enum LoginItems {
    struct Item {
        let name: String
        let path: String
        let hidden: Bool
    }

    enum Failure: Error {
        case notAllowed
        case timedOut
        case script(String)

        var message: String {
            switch self {
            case .notAllowed:
                return "Multitool n'a pas l'autorisation de piloter System Events : Réglages Système, Confidentialité et sécurité, Automatisation."
            case .timedOut:
                return "System Events n'a pas répondu, ou l'autorisation Automatisation attend une réponse."
            case .script(let text):
                return "Éléments d'ouverture de session illisibles : \(text)"
            }
        }
    }

    static func read(timeout: TimeInterval = 15) -> Result<[Item], Failure> {
        let script = """
        tell application "System Events"
            set out to ""
            repeat with anItem in every login item
                set out to out & (name of anItem) & tab & (path of anItem) & tab & (hidden of anItem) & linefeed
            end repeat
            return out
        end tell
        """
        return run(script, timeout: timeout).map { text in
            text.split(separator: "\n").compactMap { line in
                let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                guard fields.count >= 3, !fields[0].isEmpty else { return nil }
                // Some items have no path ("missing value"): listed, but can't be put back.
                let path = fields[1] == "missing value" ? "" : fields[1]
                return Item(name: fields[0], path: path, hidden: fields[2] == "true")
            }
        }
    }

    /// Deletes by path: 2 login items may share a name.
    static func remove(path: String) -> Failure? {
        let script = "tell application \"System Events\" to delete (first login item whose path is \"\(escape(path))\")"
        if case .failure(let failure) = run(script, timeout: 15) { return failure }
        return nil
    }

    static func add(path: String, hidden: Bool) -> Failure? {
        let script = "tell application \"System Events\" to make login item at end with properties {path:\"\(escape(path))\", hidden:\(hidden)}"
        if case .failure(let failure) = run(script, timeout: 15) { return failure }
        return nil
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// Runs a script with /usr/bin/osascript, which macOS attributes to
    /// Multitool for the Automation permission. A separate process rather than
    /// NSAppleScript: it can be killed when it waits too long (a permission
    /// prompt left open, System Events stuck), and NSAppleScript was measured
    /// hanging in Multitool's binary where osascript answers in 0.1 s.
    private static func run(_ source: String, timeout: TimeInterval) -> Result<String, Failure> {
        guard let result = StartupShell.run("/usr/bin/osascript", ["-e", source], timeout: timeout) else {
            return .failure(.timedOut)
        }
        guard result.succeeded else {
            // "execution error: Not authorized to send Apple events to System Events. (-1743)"
            if result.error.contains("-1743") { return .failure(.notAllowed) }
            return .failure(.script(result.message))
        }
        return .success(result.output)
    }
}
