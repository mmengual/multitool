import Foundation
import MultitoolShared

/// Runs the inventory and the actions for `StartupStore`. Every read and every
/// launchctl or System Events call runs on one serial queue, so a refresh and an
/// action never overlap; results are published on the main actor.
@MainActor
final class StartupEngine {
    private weak var store: StartupStore?
    private let queue = DispatchQueue(label: "com.mmengual.multitool.startup", qos: .utility)
    /// Touched on `queue` only.
    private let journal = StartupJournal()
    private var timer: Timer?
    private var refreshing = false
    private var refreshAgain = false
    /// A forced refresh asked while a read runs keeps its force for the next read.
    private var refreshAgainForced = false
    /// Reported once per failure, not at every 10 s refresh.
    private var journalErrorShown: String?
    /// `sfltool dumpbtm` is slow: read again after a minute, or on demand.
    private var backgroundCache: (date: Date, text: String?, unavailable: String?)?

    init(store: StartupStore) { self.store = store }

    func setVisible(_ visible: Bool) {
        timer?.invalidate()
        timer = nil
        guard visible else { return }
        HelperClient.shared.refresh()
        refresh(forceBackground: false)
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh(forceBackground: false) }
        }
    }

    func refresh() { refresh(forceBackground: true) }

    func disable(_ item: StartupItem) {
        if item.kind == .daemon {
            Task { @MainActor in await disableDaemon(item) }
            return
        }
        perform { journal in StartupActions.disable(item, journal: journal) }
    }

    func enable(_ item: StartupItem) {
        if item.kind == .daemon {
            Task { @MainActor in await enableDaemon(item) }
            return
        }
        perform { journal in StartupActions.enable(item, journal: journal) }
    }

    /// Agents and login items first, as before. Then the daemons, which need the
    /// lock open: when it stays closed, the error names the daemons left off.
    func enableAllFromJournal() {
        Task { @MainActor in
            var errors: [String] = []
            if let error = await onQueue({ journal in
                journal.load()
                return StartupActions.enableAll(journal: journal)
            }) { errors.append(error) }

            let daemons = await onQueue { journal in journal.entries.filter { $0.kind == .daemon } }
            if !daemons.isEmpty {
                if await StartupLock.shared.unlock(), let token = StartupLock.shared.token() {
                    for entry in daemons {
                        if let error = await restoreDaemon(label: entry.key, name: entry.name, token: token) {
                            errors.append(error)
                        }
                    }
                } else {
                    let names = daemons.map(\.name).joined(separator: ", ")
                    errors.append("Daemons restés coupés (cadenas fermé) : \(names).")
                }
            }
            report(errors.isEmpty ? nil : errors.joined(separator: "\n"))
            refresh(forceBackground: false)
        }
    }

    // MARK: - Daemons

    /// Locked: asks for the password first, then goes on with the action.
    /// Cancelling does nothing, without a message.
    private func authorizationToken() async -> Data? {
        if !StartupLock.shared.isUnlocked {
            guard await StartupLock.shared.unlock() else { return nil }
        }
        return StartupLock.shared.token()
    }

    private func disableDaemon(_ item: StartupItem) async {
        guard item.action == .disable else { return report(StartupActions.refusal(item)) }
        guard let label = item.label else { return report("« \(item.name) » n'a pas de label launchd.") }
        guard let token = await authorizationToken() else { return }
        // Recorded before the call: a daemon switched off without an answer stays
        // recoverable with "Tout réactiver". Nothing is switched off that the
        // journal could not record.
        let entry = StartupJournalEntry(
            date: Date(), kind: .daemon, key: label, name: item.name, hidden: nil,
            previousState: item.isLoaded ? "chargé" : "non chargé",
            plistPath: item.plistPath, appPath: item.appPath)
        let recorded: String? = await onQueue { journal in
            journal.load()
            if let reason = journal.unreadable {
                return "Rien n'est coupé : \(StartupJournal.Unreadable(reason: reason).errorDescription ?? reason)"
            }
            return StartupActions.save { try journal.record(entry) }
        }
        if let recorded { return report(recorded) }

        Log.startup.info("helper disableDaemon \(label, privacy: .public)")
        let result = await HelperClient.shared.disableDaemon(label: label, authorization: token)
        var messages: [String] = []
        switch result.ok {
        case nil:
            // Maybe switched off: the entry stays, so "Tout réactiver" can undo it.
            messages.append(Self.noAnswer(item.name))
        case false?:
            if !result.message.isEmpty { messages.append("« \(item.name) » : \(result.message)") }
            if let error = await onQueue({ journal in StartupActions.save { try journal.remove(kind: .daemon, key: label) } }) {
                messages.append(error)
            }
        case true?:
            if !result.message.isEmpty { messages.append("« \(item.name) » : \(result.message)") }
        }
        report(messages.isEmpty ? nil : messages.joined(separator: "\n"))
        refresh(forceBackground: false)
    }

    private func enableDaemon(_ item: StartupItem) async {
        guard item.action == .enable else { return report(StartupActions.refusal(item)) }
        guard let label = item.label else { return report("« \(item.name) » n'a pas de label launchd.") }
        guard let token = await authorizationToken() else { return }
        report(await restoreDaemon(label: label, name: item.name, token: token))
        refresh(forceBackground: false)
    }

    /// `launchctl enable` through the helper, then the journal entry goes. Bootstraps
    /// when the daemon was loaded before Multitool switched it off (no entry:
    /// switched off elsewhere, bootstrapped too), same rule as `enableAgent`.
    private func restoreDaemon(label: String, name: String, token: Data) async -> String? {
        let bootstrap: Bool = await onQueue { journal in
            journal.load()
            return journal.entry(kind: .daemon, key: label).map { $0.previousState == "chargé" } ?? true
        }
        Log.startup.info("helper enableDaemon \(label, privacy: .public)")
        let result = await HelperClient.shared.enableDaemon(label: label, bootstrap: bootstrap, authorization: token)
        // No answer: maybe switched back on, the entry stays until the state is read again.
        guard let ok = result.ok else { return Self.noAnswer(name) }
        var messages: [String] = []
        if !result.message.isEmpty { messages.append("« \(name) » : \(result.message)") }
        if ok, let error = await onQueue({ journal in StartupActions.save { try journal.remove(kind: .daemon, key: label) } }) {
            messages.append(error)
        }
        return messages.isEmpty ? nil : messages.joined(separator: "\n")
    }

    private static func noAnswer(_ name: String) -> String {
        "« \(name) » : pas de réponse du helper, l'état sera relu."
    }

    /// The journal is touched on `queue` only.
    private func onQueue<T>(_ work: @escaping (StartupJournal) -> T) async -> T {
        let journal = self.journal
        return await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work(journal)) }
        }
    }

    private func report(_ error: String?) {
        guard let error else { return }
        Log.startup.error("action failed: \(error, privacy: .public)")
        store?.actionError = error
    }

    // MARK: - Refresh

    private func refresh(forceBackground: Bool) {
        guard !refreshing else {
            refreshAgain = true
            refreshAgainForced = refreshAgainForced || forceBackground
            return
        }
        refreshing = true
        store?.setRefreshing(true)
        Task { @MainActor in
            let background = await backgroundItems(force: forceBackground)
            let journal = self.journal
            let helperEnabled = HelperClient.shared.state == .enabled
            let (scan, journalError) = await withCheckedContinuation {
                (continuation: CheckedContinuation<(StartupInventory.Scan, String?), Never>) in
                queue.async {
                    journal.load()
                    let scan = StartupInventory.scan(
                        journal: journal.entries, backgroundItems: background.text,
                        backgroundItemsUnavailable: background.unavailable,
                        helperEnabled: helperEnabled)
                    continuation.resume(returning: (scan, journal.unreadable))
                }
            }
            if let journalError, journalError != journalErrorShown {
                store?.actionError = "Journal de démarrage illisible (\(journalError)) : Multitool ne l'écrase pas, et ne peut ni retirer ni remettre d'élément tant qu'il n'est pas corrigé."
            }
            journalErrorShown = journalError
            store?.publish(items: scan.items, backgroundItemsUnavailable: scan.backgroundItemsUnavailable,
                           loginItemsUnavailable: scan.loginItemsUnavailable)
            refreshing = false
            store?.setRefreshing(false)
            if refreshAgain {
                let forced = refreshAgainForced
                refreshAgain = false
                refreshAgainForced = false
                refresh(forceBackground: forced)
            }
        }
    }

    private func backgroundItems(force: Bool) async -> (text: String?, unavailable: String?) {
        if !force, let cache = backgroundCache, Date().timeIntervalSince(cache.date) < 60 {
            return (cache.text, cache.unavailable)
        }
        let result: (text: String?, unavailable: String?)
        if HelperClient.shared.state != .enabled {
            // Not cached: the helper state is read asynchronously and may turn enabled soon.
            return (nil, "Éléments d'arrière-plan non lus : le helper privilégié n'est pas installé ou pas autorisé. Le reste de la liste est complet.")
        } else if let text = await HelperClient.shared.backgroundItems() {
            result = (text, nil)
        } else {
            result = (nil, "Éléments d'arrière-plan non lus : le helper n'a pas répondu à temps.")
        }
        backgroundCache = (Date(), result.text, result.unavailable)
        return result
    }

    // MARK: - Actions

    private func perform(_ work: @escaping (StartupJournal) -> String?) {
        let journal = self.journal
        queue.async {
            journal.load()
            let error = work(journal)
            Task { @MainActor in
                if let error {
                    Log.startup.error("action failed: \(error, privacy: .public)")
                    self.store?.actionError = error
                }
                self.refresh(forceBackground: false)
            }
        }
    }
}

/// launchctl and System Events changes. No plist is ever written, moved or
/// deleted, and the `system` domain is never touched. Runs on the engine's
/// queue; returns a French error message, or nil.
enum StartupActions {
    static func disable(_ item: StartupItem, journal: StartupJournal) -> String? {
        guard item.action == .disable else { return refusal(item) }
        // Nothing is switched off that the journal could not record.
        if let reason = journal.unreadable {
            return "Rien n'est coupé : \(StartupJournal.Unreadable(reason: reason).errorDescription ?? reason)"
        }
        switch item.kind {
        case .userAgent, .globalAgent, .appAgent:
            guard let label = item.label else { return "« \(item.name) » n'a pas de label launchd." }
            let target = "\(Launchd.guiDomain)/\(label)"
            guard let result = launchctl(["disable", target]) else { return timeout(item) }
            guard result.succeeded else { return "Impossible de désactiver « \(item.name) » : \(result.message)" }
            let entry = StartupJournalEntry(
                date: Date(), kind: item.kind, key: label, name: item.name, hidden: nil,
                previousState: item.isLoaded ? "chargé" : "non chargé",
                plistPath: item.plistPath, appPath: item.appPath)
            // Recorded as soon as the switch is off, before stopping the job.
            let saved = save { try journal.record(entry) }
            guard item.isLoaded else { return saved }
            // The job gets up to its ExitTimeOut (20 s at most) to quit.
            guard let bootout = launchctl(["bootout", target], timeout: 25) else {
                return join("« \(item.name) » ne se lancera plus, mais launchctl n'a pas confirmé son arrêt dans les 25 s.", saved)
            }
            if !bootout.succeeded, bootout.status != 3, bootout.status != 113 { // already gone
                return join("« \(item.name) » ne se lancera plus, mais n'a pas pu être arrêté maintenant : \(bootout.message)", saved)
            }
            return saved
        case .loginItem:
            guard let path = item.programPath else { return "« \(item.name) » n'a pas de chemin." }
            let current: [LoginItems.Item]
            switch LoginItems.read() {
            case .success(let list): current = list
            case .failure(let failure): return failure.message
            }
            guard let login = current.first(where: { $0.path == path }) else {
                return "« \(item.name) » n'est plus dans les éléments d'ouverture de session."
            }
            // Noted first, so the item can always be put back.
            let entry = StartupJournalEntry(
                date: Date(), kind: .loginItem, key: path, name: login.name, hidden: login.hidden,
                previousState: "présent", plistPath: nil, appPath: item.appPath)
            if let error = save({ try journal.record(entry) }) { return error }
            if let failure = LoginItems.remove(path: path) {
                _ = save { try journal.remove(kind: .loginItem, key: path) }
                return "Impossible de retirer « \(item.name) » : \(failure.message)"
            }
            return nil
        case .daemon, .backgroundItem:
            return refusal(item)
        }
    }

    static func enable(_ item: StartupItem, journal: StartupJournal) -> String? {
        guard item.action == .enable else { return refusal(item) }
        switch item.kind {
        case .userAgent, .globalAgent, .appAgent:
            guard let label = item.label else { return "« \(item.name) » n'a pas de label launchd." }
            return enableAgent(kind: item.kind, label: label, name: item.name, plistPath: item.plistPath,
                               isLoaded: item.isLoaded, journal: journal)
        case .loginItem:
            guard let path = item.programPath else { return "« \(item.name) » n'a pas de chemin." }
            // Already put back (double click, or "Tout réactiver" first): nothing to do.
            guard let entry = journal.entry(kind: .loginItem, key: path) else { return nil }
            switch LoginItems.read() {
            case .success(let list) where list.contains(where: { $0.path == path }):
                return save { try journal.remove(kind: .loginItem, key: path) }
            case .success:
                return addLoginItem(path: path, hidden: entry.hidden ?? false, name: item.name, journal: journal)
            case .failure(let failure):
                return failure.message
            }
        case .daemon, .backgroundItem:
            return refusal(item)
        }
    }

    static func enableAll(journal: StartupJournal) -> String? {
        var errors: [String] = []
        let loaded = Launchd.services(domain: Launchd.guiDomain)
        var presentLogin: Set<String>?
        for entry in journal.entries {
            let error: String?
            switch entry.kind {
            case .userAgent, .globalAgent, .appAgent:
                error = enableAgent(kind: entry.kind, label: entry.key, name: entry.name, plistPath: entry.plistPath,
                                    isLoaded: loaded[entry.key] != nil, journal: journal)
            case .loginItem:
                if presentLogin == nil, case .success(let list) = LoginItems.read() { presentLogin = Set(list.map(\.path)) }
                if presentLogin == nil {
                    // Without the current list, adding could create a duplicate.
                    error = "« \(entry.name) » n'a pas été remis : éléments d'ouverture de session illisibles."
                } else if presentLogin?.contains(entry.key) == true {
                    error = save { try journal.remove(kind: .loginItem, key: entry.key) }
                } else {
                    error = addLoginItem(path: entry.key, hidden: entry.hidden ?? false, name: entry.name, journal: journal)
                    if error == nil { presentLogin?.insert(entry.key) }
                }
            case .daemon, .backgroundItem:
                error = nil
            }
            if let error { errors.append(error) }
        }
        return errors.isEmpty ? nil : errors.joined(separator: "\n")
    }

    /// `launchctl enable`, then `bootstrap` when a plist exists, the job isn't
    /// loaded and it was loaded before Multitool switched it off (no journal
    /// entry: switched off elsewhere, bootstrapped too). Bootstrapping a
    /// disabled job fails with error 5, after enable it starts at once, without
    /// logging out (measured 3 December 2026). An app's SMAppService job is only
    /// enabled: macOS loads it again itself.
    private static func enableAgent(kind: StartupKind, label: String, name: String, plistPath: String?,
                                    isLoaded: Bool, journal: StartupJournal) -> String? {
        let domain = Launchd.guiDomain
        guard let result = launchctl(["enable", "\(domain)/\(label)"]) else { return "launchctl n'a pas répondu pour « \(name) »." }
        guard result.succeeded else { return "Impossible de réactiver « \(name) » : \(result.message)" }
        let wasLoaded = journal.entry(kind: kind, key: label).map { $0.previousState == "chargé" } ?? true
        let saved = save { try journal.remove(kind: kind, key: label) }
        if kind != .appAgent, wasLoaded, !isLoaded, let plistPath, FileManager.default.fileExists(atPath: plistPath) {
            guard let bootstrap = launchctl(["bootstrap", domain, plistPath]) else {
                return join("« \(name) » est réactivé pour les prochaines sessions, mais launchctl n'a pas confirmé son lancement.", saved)
            }
            if !bootstrap.succeeded, bootstrap.status != 37 { // already loaded
                return join("« \(name) » est réactivé pour les prochaines sessions, mais n'a pas pu être lancé maintenant : \(bootstrap.message)", saved)
            }
        }
        return saved
    }

    private static func addLoginItem(path: String, hidden: Bool, name: String, journal: StartupJournal) -> String? {
        guard FileManager.default.fileExists(atPath: path) else {
            return "« \(name) » ne peut pas être remis : \(path) n'existe plus."
        }
        if let failure = LoginItems.add(path: path, hidden: hidden) {
            return "Impossible de remettre « \(name) » : \(failure.message)"
        }
        return save { try journal.remove(kind: .loginItem, key: path) }
    }

    /// nil means launchctl did not answer in time: always reported, never taken for success.
    private static func launchctl(_ arguments: [String], timeout: TimeInterval = 5) -> StartupShell.Result? {
        Log.startup.info("launchctl \(arguments.joined(separator: " "), privacy: .public)")
        return StartupShell.run(Launchd.launchctl, arguments, timeout: timeout)
    }

    private static func join(_ message: String, _ other: String?) -> String {
        [message, other].compactMap { $0 }.joined(separator: "\n")
    }

    fileprivate static func save(_ body: () throws -> Void) -> String? {
        do { try body(); return nil } catch {
            return "Journal non enregistré : \(error.localizedDescription)"
        }
    }

    fileprivate static func refusal(_ item: StartupItem) -> String {
        if case .none(let why) = item.action { return "« \(item.name) » : \(why)" }
        return "Action impossible sur « \(item.name) » dans son état actuel."
    }

    private static func timeout(_ item: StartupItem) -> String {
        "launchctl n'a pas répondu pour « \(item.name) »."
    }
}
