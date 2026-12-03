import AppKit
import Combine

// Contract of the startup inventory (docs/startup-lot1-brief.md, section 3).
// The UI (UI/Monitor/StartupView.swift) codes against these types only.

/// Where an item comes from, which decides how it can be switched off.
enum StartupKind: String, Codable, CaseIterable {
    case userAgent        // ~/Library/LaunchAgents, domain gui/<uid>
    case globalAgent      // /Library/LaunchAgents, domain gui/<uid>
    case appAgent         // declared by an app (SMAppService, "submitted by smd"), domain gui/<uid>
    case daemon           // /Library/LaunchDaemons or an app's daemon, domain system: read only in this lot
    case loginItem        // System Events login item, no launchd label
    case backgroundItem   // only known through `sfltool dumpbtm` (helper), no launchd job found

    var title: String {
        switch self {
        case .userAgent: return "Agent utilisateur"
        case .globalAgent: return "Agent global"
        case .appAgent: return "Agent d'app"
        case .daemon: return "Daemon"
        case .loginItem: return "Ouverture de session"
        case .backgroundItem: return "Arrière-plan"
        }
    }
}

/// Why an item deserves a warning before it is switched off.
enum StartupSensitivity: Equatable {
    case none
    case security(String)   // known security or management agent, e.g. "Cylance"
    case managed            // imposed by an MDM profile (BTM disposition)
}

/// What the user may do on an item right now.
enum StartupAction: Equatable {
    case disable
    case enable
    case none(String)       // why not, e.g. "Demande le mot de passe, au lot suivant."
}

struct StartupItem: Identifiable, Equatable {
    /// Stable across refreshes: "<kind>:<label or path>".
    let id: String
    let kind: StartupKind
    /// launchd label, nil for a login item.
    let label: String?
    /// Readable name (brief 3.2).
    let name: String
    /// Signer of the program, else BTM developer name, else "Inconnu".
    let publisher: String
    /// The app the program belongs to, for the icon and grouping.
    let appPath: String?
    /// Program run by launchd, or the login item's path.
    let programPath: String?
    /// The plist, when there is a file.
    let plistPath: String?
    let isApple: Bool
    let isOrphan: Bool
    /// Disabled in launchd (print-disabled), or login item removed by Multitool.
    let isDisabled: Bool
    let isLoaded: Bool
    let pid: Int32?
    let runs: Int?
    let lastExitCode: String?
    let installedAt: Date?
    let sensitivity: StartupSensitivity
    /// Switched off by Multitool (present in the journal).
    let disabledByMultitool: Bool
    let action: StartupAction
}

enum StartupFilter: String, CaseIterable, Identifiable {
    case all, running, disabled, orphans, byMultitool
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return "Tous"
        case .running: return "En cours"
        case .disabled: return "Désactivés"
        case .orphans: return "Orphelins"
        case .byMultitool: return "Coupés par Multitool"
        }
    }
}

/// The inventory and its actions. Every read and every launchctl call runs off
/// the main thread, results are published on the main actor.
@MainActor
final class StartupStore: ObservableObject {
    static let shared = StartupStore()

    @Published private(set) var items: [StartupItem] = []
    @Published private(set) var lastRefresh: Date?
    @Published private(set) var refreshing = false
    /// Set when the background items could not be read (helper missing or failed).
    @Published private(set) var backgroundItemsUnavailable: String?
    /// Set when login items could not be read (Automation refused).
    @Published private(set) var loginItemsUnavailable: String?
    /// Last action error, shown once by the UI.
    @Published var actionError: String?

    /// Starts the 10 s refresh while the startup tab is shown, stops it otherwise.
    func setVisible(_ visible: Bool) { implementation.setVisible(visible) }

    func refresh() { implementation.refresh() }

    /// Switches an item off. The UI asks for confirmation first when
    /// `item.sensitivity != .none`.
    func disable(_ item: StartupItem) { implementation.disable(item) }

    func enable(_ item: StartupItem) { implementation.enable(item) }

    /// Re-enables everything in the journal.
    func enableAllFromJournal() { implementation.enableAllFromJournal() }

    // Filled by Startup/StartupInventory.swift and Startup/StartupActions.swift.
    private lazy var implementation = StartupEngine(store: self)

    // Called by the engine only.
    func publish(items: [StartupItem], backgroundItemsUnavailable: String?, loginItemsUnavailable: String?) {
        self.items = items
        self.backgroundItemsUnavailable = backgroundItemsUnavailable
        self.loginItemsUnavailable = loginItemsUnavailable
        self.lastRefresh = Date()
    }

    func setRefreshing(_ value: Bool) { refreshing = value }
}
