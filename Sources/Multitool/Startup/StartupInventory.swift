import AppKit
import MultitoolShared

/// Builds the startup inventory (docs/startup-lot1-brief.md, 3.1 and 3.2).
/// Synchronous and slow (launchctl, plists, signatures, System Events): call it
/// off the main thread only.
enum StartupInventory {
    struct Scan {
        let items: [StartupItem]
        let backgroundItemsUnavailable: String?
        let loginItemsUnavailable: String?
    }

    /// One item being assembled from the sources.
    private struct Draft {
        var kind: StartupKind
        var label: String?
        var plistPath: String?
        var program: String?
        /// The app that declared the item (SMAppService parent, login item, BTM).
        var parentApp: String?
        var isApple = false
        var isDisabled = false
        var isLoaded = false
        var pid: Int32?
        var runs: Int?
        var lastExitCode: String?
        var installedAt: Date?
        var btm: BTMRecord?
        var name: String?
        /// The app or the program is gone (leftover override).
        var isOrphan = false
        var key: String { label ?? program ?? parentApp ?? name.map { "name:\($0)" } ?? "?" }
    }

    static func scan(journal: [StartupJournalEntry], backgroundItems: String?, backgroundItemsUnavailable: String?,
                     helperEnabled: Bool) -> Scan {
        let uid = Int(getuid())
        let guiDomain = Launchd.guiDomain
        let gui = Launchd.services(domain: guiDomain)
        let system = Launchd.services(domain: "system")
        let guiDisabled = Launchd.disabled(domain: guiDomain)
        let systemDisabled = Launchd.disabled(domain: "system")
        let btm = backgroundItems.map { BackgroundItems.parse($0, uids: [uid, 0]) } ?? []

        var drafts: [Draft] = []
        var guiKnown = Set<String>(), systemKnown = Set<String>()

        // 1. Plists on disk.
        let home = NSHomeDirectory()
        let folders: [(String, StartupKind, Bool)] = [
            (home + "/Library/LaunchAgents", .userAgent, false),
            ("/Library/LaunchAgents", .globalAgent, false),
            ("/Library/LaunchDaemons", .daemon, false),
        ]
        for (folder, kind, _) in folders {
            for plist in Launchd.plists(in: folder) {
                let isDaemon = kind == .daemon
                let services = isDaemon ? system : gui
                let overrides = isDaemon ? systemDisabled : guiDisabled
                var draft = Draft(kind: kind, label: plist.label, plistPath: plist.path, program: plist.program)
                draft.isDisabled = overrides[plist.label] ?? plist.disabledKey
                if let service = services[plist.label] {
                    draft.isLoaded = true
                    draft.pid = service.pid
                }
                draft.installedAt = (try? FileManager.default.attributesOfItem(atPath: plist.path))?[.creationDate] as? Date
                if isDaemon { systemKnown.insert(plist.label) } else { guiKnown.insert(plist.label) }
                drafts.append(draft)
            }
        }
        for plist in applePlists(agents: true) {
            guiKnown.insert(plist.label)
            var draft = Draft(kind: .globalAgent, label: plist.label, plistPath: plist.path, program: plist.program)
            draft.isApple = true
            draft.isDisabled = guiDisabled[plist.label] ?? plist.disabledKey
            draft.isLoaded = gui[plist.label] != nil
            draft.pid = gui[plist.label]?.pid
            drafts.append(draft)
        }
        for plist in applePlists(agents: false) {
            systemKnown.insert(plist.label)
            var draft = Draft(kind: .daemon, label: plist.label, plistPath: plist.path, program: plist.program)
            draft.isApple = true
            draft.isDisabled = systemDisabled[plist.label] ?? plist.disabledKey
            draft.isLoaded = system[plist.label] != nil
            draft.pid = system[plist.label]?.pid
            drafts.append(draft)
        }

        // 2. Jobs launchd knows without a plist on disk: the ones an app
        // declared with SMAppService ("submitted by smd").
        let guiUnknown = gui.keys.filter { !guiKnown.contains($0) && isThirdPartyLabel($0) }
        let systemUnknown = system.keys.filter { !systemKnown.contains($0) && isThirdPartyLabel($0) }

        // 3. Details, for third-party loaded jobs only.
        var requests: [(domain: String, label: String)] = []
        for draft in drafts where !draft.isApple && draft.isLoaded {
            requests.append((draft.kind == .daemon ? "system" : guiDomain, draft.label!))
        }
        requests += guiUnknown.map { (guiDomain, $0) }
        requests += systemUnknown.map { ("system", $0) }
        let details = fetchDetails(requests)

        for index in drafts.indices where !drafts[index].isApple && drafts[index].isLoaded {
            let domain = drafts[index].kind == .daemon ? "system" : guiDomain
            guard let detail = details["\(domain)/\(drafts[index].label!)"] else { continue }
            // The same label may exist in both agent folders: only the plist
            // launchd loaded is running.
            if let path = detail.path, path.hasPrefix("/"), path != drafts[index].plistPath {
                drafts[index].isLoaded = false
                drafts[index].pid = nil
                continue
            }
            apply(detail, to: &drafts[index])
        }

        for (domain, labels, kind) in [(guiDomain, guiUnknown, StartupKind.appAgent), ("system", systemUnknown, .daemon)] {
            let overrides = domain == "system" ? systemDisabled : guiDisabled
            for label in labels.sorted() {
                guard let detail = details["\(domain)/\(label)"], detail.isSubmittedByServiceManagement else { continue }
                var draft = Draft(kind: kind, label: label)
                draft.isLoaded = true
                draft.pid = (domain == "system" ? system : gui)[label]?.pid
                draft.isDisabled = overrides[label] ?? false
                draft.parentApp = detail.parentBundleIdentifier.flatMap(appPath(bundleIdentifier:))
                apply(detail, to: &draft)
                resolveEmbedded(&draft, folder: kind == .daemon ? "LaunchDaemons" : "LaunchAgents",
                                programIdentifier: detail.programIdentifier)
                if kind == .daemon { systemKnown.insert(label) } else { guiKnown.insert(label) }
                drafts.append(draft)
            }
        }

        // 4. App agents switched off: launchd unloads them, only the override
        // remains. When no app can be found, the override is a leftover of an
        // uninstalled app: listed as an orphan.
        for (label, disabled) in guiDisabled.sorted(by: { $0.key < $1.key }) where disabled {
            guard !guiKnown.contains(label), isThirdPartyLabel(label) else { continue }
            let entry = journal.first { $0.key == label && $0.kind != .loginItem }
            let record = btm.first { $0.bareIdentifier == label }
            var app = entry?.appPath.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
            if app == nil, let parent = record?.parentIdentifier ?? record?.bundleIdentifier {
                app = appPath(bundleIdentifier: parent.bareBTMIdentifier)
            }
            if app == nil { app = guessedBundleIdentifiers(label).lazy.compactMap(appPath(bundleIdentifier:)).first }
            var draft = Draft(kind: .appAgent, label: label, parentApp: app)
            draft.isDisabled = true
            draft.isOrphan = app == nil
            resolveEmbedded(&draft, folder: "LaunchAgents", programIdentifier: nil)
            guiKnown.insert(label)
            drafts.append(draft)
        }

        // 5. Login items, and the ones Multitool removed.
        var loginUnavailable: String?
        switch LoginItems.read() {
        case .success(let list):
            for item in list {
                var draft = Draft(kind: .loginItem, label: nil, program: item.path.isEmpty ? nil : item.path)
                draft.parentApp = item.path.hasSuffix(".app") ? item.path : nil
                draft.name = item.name
                if let running = runningApp(path: item.path) {
                    draft.isLoaded = true
                    draft.pid = running
                }
                drafts.append(draft)
            }
        case .failure(let failure):
            loginUnavailable = failure.message
        }
        let presentLogin = Set(drafts.filter { $0.kind == .loginItem }.compactMap(\.program))
        for entry in journal where entry.kind == .loginItem && !presentLogin.contains(entry.key) {
            // Without the list, a removed item can't be told from a present one.
            guard loginUnavailable == nil else { break }
            var draft = Draft(kind: .loginItem, label: nil, program: entry.key)
            draft.parentApp = entry.key.hasSuffix(".app") ? entry.key : nil
            draft.name = entry.name
            draft.isDisabled = true
            drafts.append(draft)
        }

        // 6. Background items: enrich, then add what matched nothing.
        var matched = Set<Int>()
        for index in drafts.indices where !drafts[index].isApple {
            if let found = matchBTM(drafts[index], in: btm) {
                matched.insert(found)
                drafts[index].btm = btm[found]
                if drafts[index].parentApp == nil, let parent = btm[found].parentIdentifier {
                    drafts[index].parentApp = appPath(bundleIdentifier: parent.bareBTMIdentifier)
                }
            }
        }
        let apps = Set(drafts.compactMap(\.parentApp))
        for (index, record) in btm.enumerated() where !matched.contains(index) && record.isStartupType {
            // An app record is the parent of items already listed.
            if record.typeName.contains("app"), let path = record.urlPath, apps.contains(path) { continue }
            if let path = record.urlPath, path.hasPrefix("/System/") { continue }
            var draft = Draft(kind: .backgroundItem, label: nil)
            if !record.typeName.contains("app") && !record.typeName.contains("login") {
                draft.label = record.bareIdentifier
            }
            draft.program = record.executablePath ?? record.urlPath
            draft.parentApp = record.urlPath.flatMap { $0.hasSuffix(".app") ? $0 : nil }
            draft.isDisabled = !record.isEnabled
            draft.name = record.name
            draft.btm = record
            drafts.append(draft)
        }

        let items = drafts.map { finish($0, journal: journal, helperEnabled: helperEnabled) }
            .sorted { ($0.publisher, $0.name) < ($1.publisher, $1.name) }
        return Scan(items: items, backgroundItemsUnavailable: backgroundItemsUnavailable,
                    loginItemsUnavailable: loginUnavailable)
    }

    // MARK: - Pieces

    private static func isThirdPartyLabel(_ label: String) -> Bool {
        !label.hasPrefix("com.apple.") && !label.hasPrefix("application.")
            && !label.hasPrefix("NetworkExtension.")
            // System extensions run as "TEAMID.bundle.id".
            && !(label.first?.isNumber == true && label.split(separator: ".").first?.count == 10)
    }

    private static func apply(_ detail: Launchd.Detail, to draft: inout Draft) {
        draft.runs = detail.runs
        draft.lastExitCode = detail.lastExitCode
        if let pid = detail.pid { draft.pid = pid }
        if draft.program == nil { draft.program = detail.program ?? detail.firstArgument }
    }

    /// Finds the plist an app embeds for an SMAppService job, and its program.
    private static func resolveEmbedded(_ draft: inout Draft, folder: String, programIdentifier: String?) {
        guard let app = draft.parentApp, let label = draft.label else { return }
        let directory = "\(app)/Contents/Library/\(folder)"
        var candidates = ["\(directory)/\(label).plist"]
        if let programIdentifier, programIdentifier.hasPrefix("Contents/") {
            candidates.insert("\(app)/\(programIdentifier).plist", at: 0)
        }
        var plist = candidates.lazy.compactMap { Launchd.readPlist($0, bundle: app) }.first
        if plist == nil {
            plist = Launchd.plists(in: directory).first { $0.label == label }
                .flatMap { Launchd.readPlist($0.path, bundle: app) }
        }
        if let plist {
            draft.plistPath = plist.path
            if draft.program == nil { draft.program = plist.program }
        }
        draft.installedAt = (try? FileManager.default.attributesOfItem(atPath: app))?[.creationDate] as? Date
    }

    private static func fetchDetails(_ requests: [(domain: String, label: String)]) -> [String: Launchd.Detail] {
        var results: [String: Launchd.Detail] = [:]
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: requests.count) { index in
            let request = requests[index]
            guard let detail = Launchd.detail(domain: request.domain, label: request.label) else { return }
            lock.withLock { results["\(request.domain)/\(request.label)"] = detail }
        }
        return results
    }

    private static func appPath(bundleIdentifier: String) -> String? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)?.path
    }

    /// "com.macpaw.clearvpn.macos-setapp-LaunchAtLoginHelper" →
    /// "com.macpaw.clearvpn.macos-setapp", "com.bjango.istatmenus.agent" → "com.bjango.istatmenus"…
    private static func guessedBundleIdentifiers(_ label: String) -> [String] {
        var roots = [label]
        if let dash = label.lastIndex(of: "-") { roots.append(String(label[..<dash])) }
        var guesses: [String] = []
        for root in roots {
            var parts = root.split(separator: ".")
            while parts.count >= 3 {
                guesses.append(parts.joined(separator: "."))
                parts.removeLast()
            }
        }
        return guesses
    }

    private static func runningApp(path: String) -> Int32? {
        NSWorkspace.shared.runningApplications.first { $0.bundleURL?.path == path }?.processIdentifier
    }

    private static func matchBTM(_ draft: Draft, in records: [BTMRecord]) -> Int? {
        records.firstIndex { record in
            if let label = draft.label, record.bareIdentifier == label { return true }
            if let plist = draft.plistPath, record.urlPath == plist { return true }
            if let program = draft.program, record.executablePath == program || record.urlPath == program { return true }
            return false
        }
    }

    private static var appleCache: [Bool: [Launchd.PlistInfo]] = [:]
    private static let appleLock = NSLock()

    /// macOS's own plists live on the sealed system volume: read them once.
    private static func applePlists(agents: Bool) -> [Launchd.PlistInfo] {
        if let cached = appleLock.withLock({ appleCache[agents] }) { return cached }
        let list = Launchd.plists(in: agents ? "/System/Library/LaunchAgents" : "/System/Library/LaunchDaemons")
        appleLock.withLock { appleCache[agents] = list }
        return list
    }

    /// The program is gone, and its folder is readable (so it isn't merely hidden).
    private static func isMissing(_ path: String) -> Bool {
        let manager = FileManager.default
        if manager.fileExists(atPath: path) { return false }
        var folder = (path as NSString).deletingLastPathComponent
        while !folder.isEmpty, folder != "/", !manager.fileExists(atPath: folder) {
            folder = (folder as NSString).deletingLastPathComponent
        }
        return manager.isExecutableFile(atPath: folder)
    }

    private static func finish(_ draft: Draft, journal: [StartupJournalEntry], helperEnabled: Bool) -> StartupItem {
        let journalKey = draft.kind == .loginItem ? draft.program : draft.label
        let entry = journalKey.flatMap { key in
            journal.first { $0.key == key && ($0.kind == .loginItem) == (draft.kind == .loginItem) }
        }
        let id = "\(draft.kind.rawValue):\(draft.key)"

        if draft.isApple {
            return StartupItem(
                id: id, kind: draft.kind, label: draft.label,
                name: draft.label.flatMap(StartupLabels.knownName) ?? StartupLabels.cleaned(draft.label ?? "?"),
                publisher: "Apple", appPath: nil, programPath: draft.program, plistPath: draft.plistPath,
                isApple: true, isOrphan: false, isDisabled: draft.isDisabled, isLoaded: draft.isLoaded,
                pid: draft.pid, runs: nil, lastExitCode: nil, installedAt: nil, sensitivity: .none,
                disabledByMultitool: false, action: .none("Service de macOS."))
        }

        // Signer of the program, else of the app's executable.
        let signed = draft.program.flatMap { path -> String? in
            path.hasSuffix(".app") ? Bundle(path: path)?.executablePath : path
        } ?? draft.parentApp.flatMap { Bundle(path: $0)?.executablePath }
        let info = ExecutableCatalog.shared.info(path: signed, name: draft.label ?? draft.name ?? "")
        let itemAppPath = info.appPath ?? draft.parentApp
        // Mac App Store apps are signed by Apple too: only macOS's own programs count.
        let appleBundle = itemAppPath.flatMap { Bundle(path: $0)?.bundleIdentifier }?.hasPrefix("com.apple.") == true
        // A third-party job running /bin/sh stays third-party.
        let isApple = draft.label?.hasPrefix("com.apple.") == true || (info.signer == .apple && appleBundle)
        let fromAppStore = itemAppPath.map { FileManager.default.fileExists(atPath: $0 + "/Contents/_MASReceipt") } ?? false

        let btmParentName = draft.btm?.parentIdentifier
            .flatMap { appPath(bundleIdentifier: $0.bareBTMIdentifier) }
            .map { FileManager.default.displayName(atPath: $0).replacingOccurrences(of: ".app", with: "") }
        let name = draft.name
            ?? draft.label.flatMap(StartupLabels.knownName)
            ?? (info.appPath != nil ? info.displayName : nil)
            ?? draft.parentApp.map { FileManager.default.displayName(atPath: $0).replacingOccurrences(of: ".app", with: "") }
            ?? btmParentName
            ?? draft.label.map(StartupLabels.cleaned)
            ?? draft.btm?.name
            ?? "Inconnu"

        let publisher: String
        switch info.signer {
        case .unknown: publisher = draft.btm?.developerName ?? "Inconnu"
        case .apple where !isApple: publisher = draft.btm?.developerName ?? (fromAppStore ? "Mac App Store" : "Apple")
        default: publisher = info.signer.label
        }

        let sensitivity: StartupSensitivity
        if let product = StartupLabels.securityProduct(label: draft.label, path: [draft.program, itemAppPath].compactMap { $0 }.joined(separator: "\n")) {
            sensitivity = .security(product)
        } else if draft.btm?.isManaged == true {
            sensitivity = .managed
        } else {
            sensitivity = .none
        }

        let action: StartupAction
        switch draft.kind {
        case _ where isApple: action = .none("Service de macOS.")
        case .daemon where draft.label == HelperIdentity.label: action = .none("Service de Multitool.")
        case .daemon where helperEnabled: action = draft.isDisabled ? .enable : .disable
        case .daemon: action = .none("Demande le helper privilégié, à installer dans Réglages, Autorisations.")
        case .backgroundItem:
            action = .none("Aucune tâche launchd trouvée : se règle dans Réglages Système, Ouverture et extensions.")
        case .loginItem where draft.program == nil:
            action = .none("Chemin inconnu : Multitool ne pourrait pas le remettre.")
        case .userAgent, .globalAgent, .appAgent, .loginItem:
            action = draft.isDisabled ? .enable : .disable
        }

        return StartupItem(
            id: id, kind: draft.kind, label: draft.label, name: name, publisher: publisher,
            appPath: itemAppPath, programPath: draft.program, plistPath: draft.plistPath,
            isApple: isApple, isOrphan: draft.isOrphan || (draft.program.map(isMissing) ?? false)
                || (draft.plistPath.map { !FileManager.default.fileExists(atPath: $0) } ?? false),
            isDisabled: draft.isDisabled, isLoaded: draft.isLoaded, pid: draft.pid,
            runs: draft.runs, lastExitCode: draft.lastExitCode, installedAt: draft.installedAt,
            sensitivity: sensitivity, disabledByMultitool: entry != nil && draft.isDisabled, action: action)
    }

    // MARK: - Debug

    /// `--startup-dump`: one line per third-party item.
    static func dump() {
        let started = Date()
        let scan = scan(journal: StartupJournal().entries, backgroundItems: nil,
                        backgroundItemsUnavailable: "Helper non utilisé en ligne de commande.",
                        helperEnabled: false)
        for item in scan.items where !item.isApple {
            let state = item.isDisabled ? "désactivé" : item.isLoaded ? (item.pid != nil ? "en cours" : "chargé") : "non chargé"
            let action: String
            switch item.action {
            case .disable: action = "Désactiver"
            case .enable: action = "Réactiver"
            case .none(let why): action = "— \(why)"
            }
            var flags: [String] = []
            if item.isOrphan { flags.append("orphelin") }
            if item.disabledByMultitool { flags.append("coupé par Multitool") }
            if case .security(let product) = item.sensitivity { flags.append("sécurité: \(product)") }
            if item.sensitivity == .managed { flags.append("géré MDM") }
            print([item.kind.title, item.name, item.publisher, state, item.pid.map { "pid \($0)" } ?? "-",
                   action, item.label ?? item.programPath ?? "", flags.joined(separator: ", ")]
                .joined(separator: " | "))
        }
        let counts = Dictionary(grouping: scan.items.filter { !$0.isApple }, by: \.kind).mapValues(\.count)
        print("total: \(scan.items.count) (Apple: \(scan.items.filter(\.isApple).count)), "
              + StartupKind.allCases.map { "\($0.title): \(counts[$0] ?? 0)" }.joined(separator: ", ")
              + String(format: ", %.1f s", Date().timeIntervalSince(started)))
        if let text = scan.loginItemsUnavailable { print("ouverture de session: \(text)") }
        if let text = scan.backgroundItemsUnavailable { print("arrière-plan: \(text)") }
    }
}

private extension String {
    /// BTM prefixes identifiers with a type number: "2.io.tailscale.ipn.macsys".
    var bareBTMIdentifier: String {
        guard let dot = firstIndex(of: "."), !self[..<dot].isEmpty, self[..<dot].allSatisfy(\.isNumber) else { return self }
        return String(self[index(after: dot)...])
    }
}
