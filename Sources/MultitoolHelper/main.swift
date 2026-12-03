import CoreServices
import Darwin
import Foundation
import MultitoolShared
import os.log
import Security

// Multitool's privileged helper. launchd starts it as root on demand, when the
// app connects to its Mach service. It reads process counters and the
// background items list (sfltool dumpbtm), and switches third-party launchd
// daemons off or back on behind an Authorization Services token (DaemonControl).
// It answers nothing to a client that isn't Multitool signed with the same team.

private let log = Logger(subsystem: "com.mmengual.multitool", category: "Helper")

final class HelperService: NSObject, MonitorHelperProtocol {
    func identity(reply: @escaping (Int, Double) -> Void) {
        reply(HelperIdentity.protocolVersion, Self.executableDate)
    }

    func snapshot(reply: @escaping (Data) -> Void) {
        Activity.touch()
        let data = (try? JSONEncoder().encode(ProcessSampler.snapshot())) ?? Data()
        reply(data)
    }

    func backgroundItems(reply: @escaping (Data) -> Void) {
        Activity.touch()
        DispatchQueue.global(qos: .utility).async {
            reply(Self.run("/usr/bin/sfltool", ["dumpbtm"], timeout: 10) ?? Data())
        }
    }

    func disableDaemon(_ label: String, authorization: Data, reply: @escaping (Bool, String) -> Void) {
        Activity.touch()
        DaemonControl.queue.async {
            let (ok, message) = DaemonControl.disable(label: label, token: authorization)
            log.info("disable \(label, privacy: .public): ok=\(ok) \(message, privacy: .public)")
            Activity.touch()
            reply(ok, message)
        }
    }

    func enableDaemon(_ label: String, bootstrap: Bool, authorization: Data, reply: @escaping (Bool, String) -> Void) {
        Activity.touch()
        DaemonControl.queue.async {
            let (ok, message) = DaemonControl.enable(label: label, bootstrap: bootstrap, token: authorization)
            log.info("enable \(label, privacy: .public) bootstrap=\(bootstrap): ok=\(ok) \(message, privacy: .public)")
            Activity.touch()
            reply(ok, message)
        }
    }

    /// Runs a fixed tool and returns its standard output, nil when it fails or
    /// takes longer than `timeout` seconds (the tool is then terminated).
    static func run(_ tool: String, _ arguments: [String], timeout: TimeInterval) -> Data? {
        guard let result = runResult(tool, arguments, timeout: timeout), result.status == 0 else { return nil }
        return result.output
    }

    struct ToolResult {
        var status: Int32
        var output: Data
        var error: String

        var text: String { String(decoding: output, as: UTF8.self) }
        /// stderr, else stdout, on one line, for a French message.
        var message: String {
            let raw = error.isEmpty ? text : error
            let line = raw.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }.joined(separator: " ")
            return line.isEmpty ? "code \(status)" : "\(line) (code \(status))"
        }
    }

    /// Runs a fixed tool and returns its exit status, standard output and
    /// standard error, nil when it can't start or takes longer than `timeout`
    /// seconds (the tool is then terminated).
    static func runResult(_ tool: String, _ arguments: [String], timeout: TimeInterval) -> ToolResult? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch {
            log.error("\(tool, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        // Read while it runs: a full pipe would block the tool.
        var output = Data()
        var errorData = Data()
        let readDone = DispatchGroup()
        readDone.enter()
        DispatchQueue(label: "helper.read.out").async {
            output = outPipe.fileHandleForReading.readDataToEndOfFile()
            readDone.leave()
        }
        readDone.enter()
        DispatchQueue(label: "helper.read.err").async {
            errorData = errPipe.fileHandleForReading.readDataToEndOfFile()
            readDone.leave()
        }
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            log.error("\(tool, privacy: .public) timed out")
            process.terminate()
            _ = readDone.wait(timeout: .now() + 1)
            return nil
        }
        guard readDone.wait(timeout: .now() + 2) == .success else {
            return ToolResult(status: process.terminationStatus, output: Data(), error: "")
        }
        return ToolResult(status: process.terminationStatus, output: output,
                          error: String(decoding: errorData, as: UTF8.self))
    }

    func exitForUpdate() {
        log.info("exit requested after an update")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { exit(0) }
    }

    static let executableDate: Double = currentExecutableDate()

    static func currentExecutableDate() -> Double {
        // launchd passes a relative argv[0] (BundleProgram): ask the kernel for the real path.
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(getpid(), &buffer, UInt32(buffer.count)) > 0 else { return 0 }
        let path = String(cString: buffer)
        let date = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date
        return date?.timeIntervalSince1970 ?? 0
    }
}

/// Exits after a few idle minutes: launchd starts the helper again on the next
/// request, so it costs nothing while the monitor is closed.
enum Activity {
    private static var last = Date()
    static func touch() { DispatchQueue.main.async { last = Date() } }
    static func startIdleTimer() {
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            if Date().timeIntervalSince(last) > 300 {
                log.info("idle, exiting")
                exit(0)
            }
        }
        // After an update the binary on disk is a new one, and the app refuses
        // to talk to a helper whose file is gone: exit so launchd starts the new one.
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { _ in
            if HelperService.currentExecutableDate() != HelperService.executableDate {
                log.info("executable replaced, exiting")
                exit(0)
            }
        }
    }
}

// MARK: - Daemons behind the lock

/// Multitool's right in the authorization database. Registered at start, before
/// the listener resumes, when it is missing or differs. An explicit rule, never
/// a named macOS rule, which would ignore the timeout and the sharing wanted.
enum DaemonRight {
    static let prompt = "Multitool veut modifier les services lancés au démarrage."

    static var definition: [String: Any] {
        [
            "class": "user",
            "group": "admin",
            "authenticate-user": true,
            "shared": false,
            "timeout": 300,
            // Otherwise the helper, root, would get the right without a password.
            "allow-root": false,
            "session-owner": false,
            "version": 1,
            "default-prompt": ["": prompt],
        ]
    }

    static func register() {
        let name = HelperIdentity.daemonsRight
        var current: CFDictionary?
        if AuthorizationRightGet(name, &current) == errAuthorizationSuccess,
           let stored = current as? [String: Any], matches(stored) {
            log.info("authorization right present")
            return
        }
        var reference: AuthorizationRef?
        let created = AuthorizationCreate(nil, nil, [], &reference)
        guard created == errAuthorizationSuccess, let reference else {
            log.error("authorization right: AuthorizationCreate failed, status \(created)")
            return
        }
        defer { AuthorizationFree(reference, []) }
        let status = AuthorizationRightSet(reference, name, definition as CFDictionary, nil, nil, nil)
        if status == errAuthorizationSuccess {
            log.info("authorization right registered")
        } else {
            log.error("authorization right registration failed, status \(status)")
        }
    }

    /// The stored rule has every key of ours with the same value. `version` is
    /// left out: the database may manage it.
    private static func matches(_ stored: [String: Any]) -> Bool {
        for (key, value) in definition where key != "version" {
            guard let found = stored[key] else { return false }
            if !(found as AnyObject).isEqual(value) { return false }
        }
        return true
    }

    /// Checks a token sent by the app: exactly 32 bytes, an authorization that
    /// holds Multitool's right now, without any interaction. Returns a French
    /// refusal, or nil.
    static func check(_ token: Data) -> String? {
        guard token.count == kAuthorizationExternalFormLength else {
            return "Autorisation invalide : déverrouillez à nouveau le cadenas."
        }
        var external = AuthorizationExternalForm()
        withUnsafeMutableBytes(of: &external) { buffer in
            _ = token.copyBytes(to: buffer)
        }
        var reference: AuthorizationRef?
        let created = AuthorizationCreateFromExternalForm(&external, &reference)
        guard created == errAuthorizationSuccess, let reference else {
            log.error("token refused: AuthorizationCreateFromExternalForm status \(created)")
            return "Autorisation invalide : déverrouillez à nouveau le cadenas."
        }
        // Not destroyRights: that would also revoke the app's own authorization.
        defer { AuthorizationFree(reference, []) }
        let status: OSStatus = HelperIdentity.daemonsRight.withCString { name in
            var item = AuthorizationItem(name: name, valueLength: 0, value: nil, flags: 0)
            return withUnsafeMutablePointer(to: &item) { pointer in
                var rights = AuthorizationRights(count: 1, items: pointer)
                return AuthorizationCopyRights(reference, &rights, nil, [.extendRights], nil)
            }
        }
        guard status == errAuthorizationSuccess else {
            log.error("token refused: AuthorizationCopyRights status \(status)")
            return "Autorisation expirée ou refusée : déverrouillez à nouveau le cadenas."
        }
        return nil
    }
}

/// Switches a third-party launchd daemon off or back on. Trusts nothing from the
/// app but the label and the bootstrap flag: the plist and the program are found
/// here, Apple's services are refused, and launchctl gets fixed arguments.
/// No file is ever written, moved or deleted.
enum DaemonControl {
    /// One action at a time.
    static let queue = DispatchQueue(label: "helper.daemons")

    static let launchctl = "/bin/launchctl"
    static let daemonsFolder = "/Library/LaunchDaemons"

    /// A daemon as the helper found it.
    struct Daemon {
        enum Source { case plist, serviceManagement, backgroundItem }
        var source: Source
        var plistPath: String?
        var program: String
        var isLoaded: Bool
    }

    static func disable(label: String, token: Data) -> (Bool, String) {
        let daemon: Daemon
        switch checked(label: label, token: token, enabling: false) {
        case .failure(let refusal): return (false, refusal.message)
        case .success(let found): daemon = found
        }
        let target = "system/\(label)"
        guard let result = HelperService.runResult(launchctl, ["disable", target], timeout: 10) else {
            return (false, "launchctl n'a pas répondu, « \(label) » n'est pas désactivé.")
        }
        guard result.status == 0 else {
            return (false, "Impossible de désactiver « \(label) » : \(result.message)")
        }
        guard daemon.isLoaded else { return (true, "") }
        // The job gets up to its ExitTimeOut (20 s at most) to quit.
        guard let bootout = HelperService.runResult(launchctl, ["bootout", target], timeout: 25) else {
            return (true, "« \(label) » ne se lancera plus, mais launchctl n'a pas confirmé son arrêt dans les 25 s.")
        }
        if bootout.status != 0, bootout.status != 3, bootout.status != 113 { // 3, 113: already gone
            return (true, "« \(label) » ne se lancera plus, mais n'a pas pu être arrêté maintenant : \(bootout.message)")
        }
        return (true, "")
    }

    static func enable(label: String, bootstrap: Bool, token: Data) -> (Bool, String) {
        let daemon: Daemon
        switch checked(label: label, token: token, enabling: true) {
        case .failure(let refusal): return (false, refusal.message)
        case .success(let found): daemon = found
        }
        let target = "system/\(label)"
        guard let result = HelperService.runResult(launchctl, ["enable", target], timeout: 10) else {
            return (false, "launchctl n'a pas répondu, « \(label) » n'est pas réactivé.")
        }
        guard result.status == 0 else {
            return (false, "Impossible de réactiver « \(label) » : \(result.message)")
        }
        // An app's daemon: enable only, launchd starts it on demand.
        guard bootstrap, daemon.source == .plist, let plist = daemon.plistPath, !daemon.isLoaded else {
            return (true, "")
        }
        guard let load = HelperService.runResult(launchctl, ["bootstrap", "system", plist], timeout: 25) else {
            return (true, "« \(label) » est réactivé, mais launchctl n'a pas confirmé son lancement dans les 25 s.")
        }
        if load.status != 0, load.status != 37 { // 37: already loaded
            return (true, "« \(label) » est réactivé, mais n'a pas pu être lancé maintenant : \(load.message)")
        }
        return (true, "")
    }

    struct Refusal: Error { var message: String }

    /// Checks 1 to 4, in order, refusing at the first failure.
    private static func checked(label: String, token: Data, enabling: Bool) -> Result<Daemon, Refusal> {
        // 1. The token.
        if let refusal = DaemonRight.check(token) { return .failure(Refusal(message: refusal)) }
        // 2. The label.
        if let refusal = checkLabel(label) { return .failure(Refusal(message: refusal)) }
        // 3. The daemon, found by the helper.
        guard let daemon = find(label: label, enabling: enabling) else {
            return .failure(Refusal(message: "« \(label) » n'est pas un daemon tiers que Multitool sait retrouver."))
        }
        // 4. Its program.
        if let refusal = checkProgram(daemon.program, label: label) { return .failure(Refusal(message: refusal)) }
        return .success(daemon)
    }

    // MARK: 2. Label

    static func checkLabel(_ label: String) -> String? {
        let valid = label.utf8.count <= 255
            && label.range(of: "^[A-Za-z0-9._-]{1,255}$", options: .regularExpression) != nil
        guard valid else { return "Label launchd invalide." }
        if label.lowercased().hasPrefix("com.apple.") {
            return "« \(label) » est un service d'Apple : Multitool n'y touche pas."
        }
        if label == HelperIdentity.label {
            return "« \(label) » est le helper de Multitool : le couper fermerait le cadenas."
        }
        return nil
    }

    // MARK: 3. Daemon

    private static func find(label: String, enabling: Bool) -> Daemon? {
        let detail = printDetail(label: label)
        // A plist of /Library/LaunchDaemons whose Label is this label.
        if let plist = daemonPlist(label: label) {
            var program = plist.program
            if program == nil, let bundleProgram = plist.bundleProgram {
                program = bundleProgramPath(bundleProgram, associated: plist.associated, detail: detail)
            }
            guard let program else {
                log.error("\(label, privacy: .public): plist without a program the helper can find")
                return nil
            }
            return Daemon(source: .plist, plistPath: plist.path, program: program, isLoaded: detail != nil)
        }
        // An app's daemon declared with SMAppService, loaded.
        if let detail {
            guard detail.isSubmittedByServiceManagement else {
                log.error("\(label, privacy: .public): loaded but neither in \(daemonsFolder, privacy: .public) nor from SMAppService")
                return nil
            }
            guard let program = serviceManagementProgram(label: label, detail: detail) else {
                log.error("\(label, privacy: .public): SMAppService daemon whose program can't be found")
                return nil
            }
            return Daemon(source: .serviceManagement, plistPath: nil, program: program, isLoaded: true)
        }
        // An app's daemon already switched off, that launchctl no longer knows:
        // only to switch it back on, from its background item record.
        guard enabling, let record = backgroundRecord(label: label) else { return nil }
        if let developer = record.developerName, developer.lowercased().hasPrefix("apple") {
            log.error("\(label, privacy: .public): background item published by Apple")
            return nil
        }
        guard let program = recordProgram(record) else {
            log.error("\(label, privacy: .public): background item whose program can't be found")
            return nil
        }
        return Daemon(source: .backgroundItem, plistPath: nil, program: program, isLoaded: false)
    }

    struct PlistInfo {
        var path: String
        var program: String?
        var bundleProgram: String?
        var associated: [String]
    }

    /// The plist of /Library/LaunchDaemons whose Label is `label`, read only when
    /// it is a regular file (no symbolic link), owned by root, that neither the
    /// group nor the others can write.
    private static func daemonPlist(label: String) -> PlistInfo? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: daemonsFolder)) ?? []
        // The usual name first, then every other plist.
        let ordered = ["\(label).plist"] + names.filter { $0.hasSuffix(".plist") && $0 != "\(label).plist" }.sorted()
        for name in ordered {
            let path = "\(daemonsFolder)/\(name)"
            var info = stat()
            guard lstat(path, &info) == 0 else { continue }
            guard (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == 0,
                  (info.st_mode & (S_IWGRP | S_IWOTH)) == 0 else {
                if name == "\(label).plist" {
                    log.error("\(path, privacy: .public) ignored: link, not owned by root or writable by others")
                }
                continue
            }
            guard let dictionary = NSDictionary(contentsOfFile: path) as? [String: Any],
                  dictionary["Label"] as? String == label else { continue }
            let associated: [String]
            switch dictionary["AssociatedBundleIdentifiers"] {
            case let list as [String]: associated = list
            case let single as String: associated = [single]
            default: associated = []
            }
            return PlistInfo(
                path: path,
                program: dictionary["Program"] as? String ?? (dictionary["ProgramArguments"] as? [String])?.first,
                bundleProgram: dictionary["BundleProgram"] as? String,
                associated: associated)
        }
        return nil
    }

    /// `BundleProgram` is relative to the app's bundle: the program launchd
    /// resolved when the daemon is loaded, else the bundle of one of the
    /// `AssociatedBundleIdentifiers`.
    private static func bundleProgramPath(_ relative: String, associated: [String], detail: Detail?) -> String? {
        if let program = detail?.program, program.hasPrefix("/") { return program }
        for identifier in associated {
            for app in appPaths(bundleIdentifier: identifier) {
                let path = (app as NSString).appendingPathComponent(relative)
                if FileManager.default.fileExists(atPath: path) { return path }
            }
        }
        return nil
    }

    /// An SMAppService daemon's program: what launchd reports, the running
    /// process, its background item record, or its app's bundle.
    private static func serviceManagementProgram(label: String, detail: Detail) -> String? {
        if let program = detail.program, program.hasPrefix("/") { return program }
        if let pid = detail.pid, pid > 0 {
            var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            if proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 { return String(cString: buffer) }
        }
        if let record = backgroundRecord(label: label), let program = recordProgram(record) { return program }
        if let parent = detail.parentBundleIdentifier, let relative = detail.programIdentifier,
           relative.hasPrefix("Contents/") {
            for app in appPaths(bundleIdentifier: parent) {
                let path = (app as NSString).appendingPathComponent(relative)
                if FileManager.default.fileExists(atPath: path) { return path }
            }
        }
        return nil
    }

    private static func appPaths(bundleIdentifier: String) -> [String] {
        guard let urls = LSCopyApplicationURLsForBundleIdentifier(bundleIdentifier as CFString, nil)?
            .takeRetainedValue() as? [URL] else { return [] }
        return urls.filter(\.isFileURL).map(\.path)
    }

    // MARK: launchctl print

    struct Detail {
        var path: String?
        var managedBy: String?
        var program: String?
        var programIdentifier: String?
        var parentBundleIdentifier: String?
        var pid: Int32?

        var isSubmittedByServiceManagement: Bool {
            managedBy == "com.apple.xpc.ServiceManagement" || path?.contains("submitted by smd") == true
        }
    }

    /// `launchctl print system/<label>`, nil when the daemon isn't loaded.
    static func printDetail(label: String) -> Detail? {
        guard let result = HelperService.runResult(launchctl, ["print", "system/\(label)"], timeout: 10),
              result.status == 0 else { return nil }
        var detail = Detail()
        // Top-level "\tkey = value" lines; nested blocks have deeper indentation.
        for raw in result.text.split(separator: "\n") {
            let line = String(raw)
            guard line.hasPrefix("\t"), !line.hasPrefix("\t\t"), let equal = line.range(of: " = ") else { continue }
            let key = line[line.index(after: line.startIndex)..<equal.lowerBound]
            let value = String(line[equal.upperBound...]).trimmingCharacters(in: .whitespaces)
            switch key {
            case "path": detail.path = value
            case "managed_by": detail.managedBy = value
            case "program": detail.program = value
            case "program identifier":
                // "Contents/MacOS/x (mode: 2)"
                detail.programIdentifier = value.components(separatedBy: " (mode:").first
            case "parent bundle identifier": detail.parentBundleIdentifier = value
            case "pid": detail.pid = Int32(value)
            default: break
            }
        }
        return detail
    }

    // MARK: sfltool dumpbtm

    struct Record {
        var type = ""
        var identifier: String?
        var developerName: String?
        var executablePath: String?
        var url: String?
        var parentIdentifier: String?
    }

    /// The daemon record of `sfltool dumpbtm` whose identifier is `label`
    /// (possibly behind a numeric type prefix, "16.").
    private static func backgroundRecord(label: String) -> Record? {
        guard let data = HelperService.run("/usr/bin/sfltool", ["dumpbtm"], timeout: 10) else { return nil }
        var records: [Record] = []
        var current: Record?
        for raw in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            // " #12:" starts a record; "#1: 16.x" inside a record is an embedded item.
            if line.hasPrefix("Records for UID")
                || (line.hasPrefix("#") && line.hasSuffix(":") && line.dropFirst().dropLast().allSatisfy(\.isNumber)) {
                if let current { records.append(current) }
                current = line.hasPrefix("#") ? Record() : nil
                continue
            }
            guard current != nil, let colon = line.range(of: ": ") else { continue }
            let key = line[..<colon.lowerBound]
            let value = String(line[colon.upperBound...]).trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty, value != "(null)" else { continue }
            switch key {
            case "Type": current?.type = value.lowercased()
            case "Identifier": current?.identifier = value
            case "Developer Name": current?.developerName = value
            case "Executable Path": current?.executablePath = value
            case "URL": current?.url = value
            case "Parent Identifier": current?.parentIdentifier = value
            default: break
            }
        }
        if let current { records.append(current) }
        return records.first { $0.type.hasPrefix("daemon") && bare($0.identifier) == label }
    }

    /// "16.com.x.helper" → "com.x.helper".
    private static func bare(_ identifier: String?) -> String? {
        guard let identifier else { return nil }
        if let dot = identifier.firstIndex(of: "."), !identifier[..<dot].isEmpty,
           identifier[..<dot].allSatisfy(\.isNumber) {
            return String(identifier[identifier.index(after: dot)...])
        }
        return identifier
    }

    /// The record's executable, made absolute with its parent app's bundle when
    /// it is relative.
    private static func recordProgram(_ record: Record) -> String? {
        guard let executable = record.executablePath else { return nil }
        if executable.hasPrefix("/") { return executable }
        if executable.hasPrefix("file://"), let url = URL(string: executable), url.isFileURL { return url.path }
        guard let parent = bare(record.parentIdentifier) else { return nil }
        for app in appPaths(bundleIdentifier: parent) {
            let path = (app as NSString).appendingPathComponent(executable)
            if FileManager.default.fileExists(atPath: path) { return path }
        }
        return nil
    }

    // MARK: 4. Program

    /// Refuses a program of the system's folders, or one signed by Apple
    /// (`anchor apple`, which only Apple meets, unlike `anchor apple generic`).
    static func checkProgram(_ program: String, label: String) -> String? {
        guard program.hasPrefix("/") else { return "Le programme de « \(label) » est introuvable." }
        let refusal = "« \(label) » lance un programme d'Apple : Multitool n'y touche pas."
        let standardized = (program as NSString).standardizingPath
        let resolved = URL(fileURLWithPath: standardized).resolvingSymlinksInPath().path
        for path in Set([program, standardized, resolved]) where isSystemPath(path) { return refusal }
        if isSignedByApple(resolved) { return refusal }
        return nil
    }

    private static func isSystemPath(_ path: String) -> Bool {
        if path.hasPrefix("/usr/local/") { return false }
        return ["/System/", "/usr/", "/bin/", "/sbin/"].contains { path.hasPrefix($0) }
            || ["/System", "/usr", "/bin", "/sbin"].contains(path)
    }

    private static func isSignedByApple(_ path: String) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess,
              let code else { return false }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString("anchor apple" as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return true } // can't tell: refuse
        // Basic validation is enough: a program that claims Apple's signature is refused anyway.
        let flags = SecCSFlags(rawValue: kSecCSBasicValidateOnly)
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }
}

final class ListenerDelegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: MonitorHelperProtocol.self)
        connection.exportedObject = HelperService()
        connection.resume()
        return true
    }
}

let delegate = ListenerDelegate()
let listener = NSXPCListener(machServiceName: HelperIdentity.machService)
// Rejects any client that doesn't satisfy the requirement, before the delegate sees it.
listener.setConnectionCodeSigningRequirement(HelperIdentity.clientRequirement)
listener.delegate = delegate
// The right must exist before the app asks for it.
DaemonRight.register()
listener.resume()
Activity.startIdleTimer()
log.info("helper started, uid=\(getuid())")
RunLoop.main.run()
