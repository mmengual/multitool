import Foundation

/// Runs a command-line tool off the main thread, with a deadline.
enum StartupShell {
    struct Result {
        let status: Int32
        let output: String
        let error: String
        var succeeded: Bool { status == 0 }
        /// What to show the user when the command failed.
        var message: String {
            let text = (error.isEmpty ? output : error).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? "code \(status)" : "\(text) (code \(status))"
        }
    }

    /// Runs `tool`, nil when it could not start or exceeded `timeout` seconds
    /// (it is then terminated). Never call it on the main thread.
    static func run(_ tool: String, _ arguments: [String], timeout: TimeInterval = 5) -> Result? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let outPipe = Pipe(), errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch {
            Log.startup.error("\(tool, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        // Drain both pipes while the tool runs: a full pipe would block it.
        let reads = DispatchGroup()
        let box = OutputBox()
        DispatchQueue.global(qos: .utility).async(group: reads) {
            box.set(out: outPipe.fileHandleForReading.readDataToEndOfFile())
        }
        DispatchQueue.global(qos: .utility).async(group: reads) {
            box.set(err: errPipe.fileHandleForReading.readDataToEndOfFile())
        }
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            Log.startup.error("\(tool, privacy: .public) \(arguments.joined(separator: " "), privacy: .public) timed out")
            process.terminate()
            return nil
        }
        _ = reads.wait(timeout: .now() + 2)
        let (out, err) = box.get()
        return Result(status: process.terminationStatus,
                      output: String(decoding: out, as: UTF8.self),
                      error: String(decoding: err, as: UTF8.self))
    }

    private final class OutputBox: @unchecked Sendable {
        private var out = Data(), err = Data()
        private let lock = NSLock()
        func set(out data: Data) { lock.withLock { out = data } }
        func set(err data: Data) { lock.withLock { err = data } }
        func get() -> (Data, Data) { lock.withLock { (out, err) } }
    }
}

/// Read-only views of launchd, parsed from `launchctl print` output. The format
/// is meant for people, so every parser skips what it doesn't recognize.
enum Launchd {
    static let launchctl = "/bin/launchctl"
    static var uid: uid_t { getuid() }
    static var guiDomain: String { "gui/\(uid)" }

    struct Service {
        let label: String
        let pid: Int32?
        /// Last exit status column: "-", "0", "78", "(pe)"…
        let status: String
    }

    /// Loaded services of a domain ("gui/501", "system"), by label.
    static func services(domain: String) -> [String: Service] {
        guard let result = StartupShell.run(launchctl, ["print", domain]), result.succeeded else { return [:] }
        return parseServices(result.output)
    }

    /// Lines of the top-level `services = { … }` block:
    /// "\t\t   79055      - \tlabel".
    static func parseServices(_ text: String) -> [String: Service] {
        var services: [String: Service] = [:]
        var inside = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if !inside {
                if line.hasPrefix("\tservices = {") { inside = true }
                continue
            }
            if line.hasPrefix("\t}") { break }
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard fields.count >= 3, let pid = Int32(fields[0]) else { continue }
            let label = fields[2...].joined(separator: " ")
            services[label] = Service(label: label, pid: pid > 0 ? pid : nil, status: String(fields[1]))
        }
        return services
    }

    /// Override switches of a domain: label → disabled.
    static func disabled(domain: String) -> [String: Bool] {
        guard let result = StartupShell.run(launchctl, ["print-disabled", domain]), result.succeeded else { return [:] }
        return parseDisabled(result.output)
    }

    /// Lines like "\t\t"com.bjango.istatmenus.agent" => disabled".
    static func parseDisabled(_ text: String) -> [String: Bool] {
        var states: [String: Bool] = [:]
        for line in text.split(separator: "\n") {
            guard let arrow = line.range(of: "\" => ") else { continue }
            let head = line[..<arrow.lowerBound]
            guard let quote = head.firstIndex(of: "\"") else { continue }
            let label = String(head[head.index(after: quote)...])
            let value = line[arrow.upperBound...].trimmingCharacters(in: .whitespaces)
            states[label] = value.hasPrefix("disabled")
        }
        return states
    }

    struct Detail {
        var path: String?
        var type: String?
        var managedBy: String?
        var state: String?
        var program: String?
        var programIdentifier: String?
        var parentBundleIdentifier: String?
        var runs: Int?
        var lastExitCode: String?
        var pid: Int32?
        var firstArgument: String?

        /// Declared by an app with SMAppService and registered by smd.
        var isSubmittedByServiceManagement: Bool {
            managedBy == "com.apple.xpc.ServiceManagement" || path?.contains("submitted by smd") == true
        }
    }

    /// `launchctl print <domain>/<label>`, nil when the service isn't loaded.
    static func detail(domain: String, label: String) -> Detail? {
        guard let result = StartupShell.run(launchctl, ["print", "\(domain)/\(label)"]), result.succeeded else { return nil }
        return parseDetail(result.output)
    }

    /// Top-level "\tkey = value" lines; nested blocks have deeper indentation.
    static func parseDetail(_ text: String) -> Detail {
        var detail = Detail()
        var inArguments = false
        for raw in text.split(separator: "\n") {
            let line = String(raw)
            if inArguments {
                if line.hasPrefix("\t}") { inArguments = false; continue }
                if detail.firstArgument == nil, line.hasPrefix("\t\t") {
                    detail.firstArgument = line.trimmingCharacters(in: .whitespaces)
                }
                continue
            }
            guard line.hasPrefix("\t"), !line.hasPrefix("\t\t"), let equal = line.range(of: " = ") else { continue }
            let key = line[line.index(after: line.startIndex)..<equal.lowerBound]
            let value = String(line[equal.upperBound...]).trimmingCharacters(in: .whitespaces)
            switch key {
            case "path": detail.path = value
            case "type": detail.type = value
            case "managed_by": detail.managedBy = value
            case "state": detail.state = value
            case "program": detail.program = value
            case "program identifier":
                // "Contents/Library/LaunchAgents/x (mode: 2)"
                detail.programIdentifier = value.components(separatedBy: " (mode:").first
            case "parent bundle identifier": detail.parentBundleIdentifier = value
            case "runs": detail.runs = Int(value)
            case "last exit code": detail.lastExitCode = value
            case "pid": detail.pid = Int32(value)
            case "arguments": if value == "{" && detail.firstArgument == nil { inArguments = true }
            default: break
            }
        }
        return detail
    }

    /// What a launchd plist declares, read without launchd.
    struct PlistInfo {
        let path: String
        let label: String
        /// Program, ProgramArguments[0], or BundleProgram resolved against `bundle`.
        let program: String?
        let disabledKey: Bool
        let associatedBundleIdentifiers: [String]
    }

    static func readPlist(_ path: String, bundle: String? = nil) -> PlistInfo? {
        guard let dictionary = NSDictionary(contentsOfFile: path) as? [String: Any] else { return nil }
        // Some updaters empty their plist instead of deleting it (Google
        // Keystone): the file name stands for the label.
        let label = dictionary["Label"] as? String
            ?? ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        var program = dictionary["Program"] as? String
            ?? (dictionary["ProgramArguments"] as? [String])?.first
        if program == nil, let bundleProgram = dictionary["BundleProgram"] as? String, let bundle {
            program = (bundle as NSString).appendingPathComponent(bundleProgram)
        }
        let associated: [String]
        switch dictionary["AssociatedBundleIdentifiers"] {
        case let list as [String]: associated = list
        case let single as String: associated = [single]
        default: associated = []
        }
        return PlistInfo(path: path, label: label, program: program,
                         disabledKey: dictionary["Disabled"] as? Bool ?? false,
                         associatedBundleIdentifiers: associated)
    }

    /// Every launchd plist of a folder (other files are ignored). A plist only
    /// root can read, or a broken link, still counts, under its file name.
    static func plists(in folder: String) -> [PlistInfo] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return [] }
        return names.filter { $0.hasSuffix(".plist") }.sorted().map { name in
            let path = (folder as NSString).appendingPathComponent(name)
            return readPlist(path) ?? PlistInfo(path: path, label: (name as NSString).deletingPathExtension,
                                                program: nil, disabledKey: false, associatedBundleIdentifiers: [])
        }
    }
}
