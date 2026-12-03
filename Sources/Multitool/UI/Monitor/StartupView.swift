import AppKit
import SwiftUI

/// The "Démarrage" tab of the monitor: what starts by itself at login, grouped by
/// publisher, with the means to switch an item off and back on
/// (docs/startup-lot1-brief.md, sections 3.3 and 3.4).
struct StartupView: View {
    @ObservedObject private var store = StartupStore.shared
    @ObservedObject private var helper = HelperClient.shared
    @State private var filter: StartupFilter = .all
    @State private var showApple = false
    @State private var query = ""
    @State private var expanded: Set<String> = []
    /// The sensitive item waiting for the user's confirmation.
    @State private var pendingDisable: StartupItem?

    #if DEBUG
    /// Sample list for SwiftUI previews only, never set on the real path.
    var previewItems: [StartupItem]?
    private var source: [StartupItem] { previewItems ?? store.items }
    #else
    private var source: [StartupItem] { store.items }
    #endif

    var body: some View {
        VStack(spacing: 0) {
            controls
                .padding(.horizontal, Orbe.Densite.marge)
                .padding(.bottom, Orbe.Space.s5)
            ScrollView {
                VStack(alignment: .leading, spacing: Orbe.Space.s7) {
                    if let reason = store.backgroundItemsUnavailable { backgroundBanner(reason) }
                    if let reason = store.loginItemsUnavailable { loginBanner(reason) }
                    if helper.state != .enabled, source.contains(where: { $0.kind == .daemon && !$0.isApple }) {
                        helperBanner
                    }
                    content
                }
                .padding(.horizontal, Orbe.Densite.marge)
                .padding(.bottom, Orbe.Densite.marge)
            }
        }
        .onAppear { store.setVisible(true) }
        .onDisappear { store.setVisible(false) }
        .alert("Désactiver cet élément ?",
               isPresented: Binding(get: { pendingDisable != nil },
                                    set: { if !$0 { pendingDisable = nil } }),
               presenting: pendingDisable) { item in
            Button("Désactiver quand même", role: .destructive) { store.disable(item) }
            Button("Annuler", role: .cancel) {}
        } message: { item in
            Text(Self.riskMessage(for: item))
        }
        .background(
            Color.clear.alert("Action impossible",
                              isPresented: Binding(get: { store.actionError != nil },
                                                   set: { if !$0 { store.actionError = nil } })) {
                Button("OK", role: .cancel) { store.actionError = nil }
            } message: {
                Text(store.actionError ?? "")
            }
        )
    }

    // MARK: Controls

    private var controls: some View {
        VStack(alignment: .leading, spacing: Orbe.Space.s4) {
            HStack(spacing: Orbe.Space.s4) {
                OrbeSegmented(selection: $filter, options: StartupFilter.allCases.map { ($0, $0.title) })
                Spacer(minLength: Orbe.Space.s3)
                if helper.state == .enabled { StartupLockButton() }
                if let last = store.lastRefresh {
                    Text("Mis à jour à \(Self.time.string(from: last))")
                        .orbe(.texteS, Orbe.texte2).lineLimit(1)
                }
                Button { store.refresh() } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(OrbeButtonStyle(compact: true))
                .disabled(store.refreshing)
                .help("Relire les éléments de démarrage")
            }
            HStack(spacing: Orbe.Space.s5) {
                searchField
                Toggle(isOn: $showApple) {
                    Text("Montrer les services Apple").orbe(.texte, Orbe.texte2)
                }
                .toggleStyle(.orbe)
                Spacer(minLength: Orbe.Space.s3)
                if source.contains(where: \.disabledByMultitool) {
                    Button("Tout réactiver") { store.enableAllFromJournal() }.buttonStyle(.orbe)
                        .help("Remet en route tout ce que Multitool a coupé")
                }
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: Orbe.Space.s3) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Orbe.texte2)
            TextField("Rechercher", text: $query)
                .textFieldStyle(.plain)
                .font(Orbe.font(.texte))
                .foregroundStyle(Orbe.texte)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(Orbe.texte2)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, Orbe.Space.s4)
        .frame(width: 220, height: Orbe.Densite.controle)
        .overlay(RoundedRectangle(cornerRadius: Orbe.Rayon.s).strokeBorder(Orbe.filetFort, lineWidth: 1))
    }

    // MARK: Banners

    private func backgroundBanner(_ reason: String) -> some View {
        OrbePanel {
            OrbeRow(title: "Éléments d'arrière-plan illisibles", detail: reason, icon: "exclamationmark.triangle")
        }
    }

    private var helperBanner: some View {
        OrbePanel {
            OrbeRow(title: "Daemons non modifiables",
                    detail: "Le helper privilégié n'est pas installé ou pas autorisé (Réglages, Autorisations).",
                    icon: "lock.slash")
        }
    }

    private func loginBanner(_ reason: String) -> some View {
        OrbePanel {
            OrbeRow(title: "Éléments d'ouverture de session illisibles", detail: reason, icon: "lock.shield") {
                Button("Ouvrir les réglages") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.orbe)
            }
        }
    }

    // MARK: List

    @ViewBuilder
    private var content: some View {
        let groups = self.groups
        if groups.isEmpty {
            OrbePanel {
                if store.refreshing && source.isEmpty {
                    OrbeRow(title: "Lecture en cours", detail: "Inventaire des éléments lancés au démarrage.") {
                        OrbeBadge(ton: .info, text: "Patientez")
                    }
                } else {
                    OrbeRow(title: "Aucun élément", detail: emptyDetail)
                }
            }
        } else {
            ForEach(groups, id: \.publisher) { group in
                OrbeSection(title: group.publisher) {
                    ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { OrbeFilet() }
                        StartupRow(item: item, expanded: expanded.contains(item.id),
                                   toggle: {
                                       if expanded.contains(item.id) { expanded.remove(item.id) } else { expanded.insert(item.id) }
                                   },
                                   act: { act(on: item) })
                    }
                }
            }
        }
    }

    private var emptyDetail: String {
        if !query.isEmpty { return "Aucun élément ne correspond à « \(query) »." }
        if !showApple && source.contains(where: \.isApple) {
            return "Les services Apple sont masqués. Activez « Montrer les services Apple » pour les voir."
        }
        return "Rien ne correspond à ce filtre."
    }

    private struct StartupGroup {
        let publisher: String
        let items: [StartupItem]
    }

    /// Items passing the filter, the Apple switch and the search, grouped by
    /// publisher: sections by name, Apple's last.
    private var groups: [StartupGroup] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        let visible = source.filter { item in
            guard showApple || !item.isApple else { return false }
            guard matches(item) else { return false }
            guard !needle.isEmpty else { return true }
            return [item.name, item.publisher, item.label ?? ""].contains {
                $0.localizedCaseInsensitiveContains(needle)
            }
        }
        return Dictionary(grouping: visible, by: \.publisher)
            .map { StartupGroup(publisher: $0.key,
                         items: $0.value.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) }
            .sorted { lhs, rhs in
                let lhsApple = lhs.items.allSatisfy(\.isApple), rhsApple = rhs.items.allSatisfy(\.isApple)
                if lhsApple != rhsApple { return !lhsApple }
                return lhs.publisher.localizedCaseInsensitiveCompare(rhs.publisher) == .orderedAscending
            }
    }

    private func matches(_ item: StartupItem) -> Bool {
        switch filter {
        case .all: return true
        case .running: return item.pid != nil
        case .disabled: return item.isDisabled
        case .orphans: return item.isOrphan
        case .byMultitool: return item.disabledByMultitool
        }
    }

    // MARK: Actions

    private func act(on item: StartupItem) {
        switch item.action {
        case .disable:
            if item.sensitivity == .none { store.disable(item) } else { pendingDisable = item }
        case .enable:
            store.enable(item)
        case .none:
            break
        }
    }

    /// The risk named in the confirmation, brief section 3.3.
    private static func riskMessage(for item: StartupItem) -> String {
        switch item.sensitivity {
        case .security(let name):
            return "Couper \(name) peut rendre le poste non conforme pour l'entreprise ou couper l'accès VPN."
        case .managed:
            return "Cet élément est imposé par le profil de gestion (MDM) de l'entreprise, qui peut le remettre en route."
        case .none:
            return ""
        }
    }

    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.timeStyle = .medium
        formatter.dateStyle = .none
        return formatter
    }()
}

// MARK: - Lock

/// The lock in front of the daemons: closed, a click asks for the password; open,
/// it shows the time left and a click closes it again.
private struct StartupLockButton: View {
    @ObservedObject private var lock = StartupLock.shared

    var body: some View {
        if let until = lock.unlockedUntil {
            Button { lock.lock() } label: {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let left = max(0, Int(until.timeIntervalSince(context.date).rounded(.up)))
                    label("lock.open", "Se referme dans \(left / 60):\(String(format: "%02d", left % 60))")
                }
            }
            .buttonStyle(OrbeButtonStyle(compact: true))
            .help("Refermer le cadenas")
        } else {
            Button { Task { await lock.unlock() } } label: {
                label("lock", "Déverrouiller pour modifier les daemons")
            }
            .buttonStyle(OrbeButtonStyle(compact: true))
            .help("Demande le mot de passe de l'administrateur")
        }
    }

    private func label(_ icon: String, _ text: String) -> some View {
        HStack(spacing: Orbe.Space.s3) {
            Image(systemName: icon).font(.system(size: 12, weight: .medium))
            Text(text)
        }
    }
}

// MARK: - Row

/// One startup item: icon, name, kind, state, action, and the details when expanded.
private struct StartupRow: View {
    let item: StartupItem
    let expanded: Bool
    let toggle: () -> Void
    let act: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Orbe.Densite.ecart) {
                Button(action: toggle) {
                    HStack(spacing: Orbe.Densite.ecart) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .medium)).foregroundStyle(Orbe.texte2).frame(width: 10)
                        Image(nsImage: StartupIcons.icon(for: item)).resizable().frame(width: 20, height: 20)
                        identity
                        Spacer(minLength: Orbe.Space.s3)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                OrbeBadge(ton: .neutre, text: item.kind.title)
                    .frame(width: 136, alignment: .leading)
                stateBadge.frame(width: 150, alignment: .leading)
                actionButton.frame(width: 104, alignment: .trailing)
            }
            .padding(.horizontal, Orbe.Densite.padPanneau)
            .frame(minHeight: 44)
            .contextMenu { menu }

            if expanded { details }
        }
    }

    /// Name over a second line: security badge, and the label or the reason why
    /// nothing can be done.
    private var identity: some View {
        VStack(alignment: .leading, spacing: Orbe.Space.s1) {
            Text(item.name).orbe(.texte).lineLimit(1)
            HStack(spacing: Orbe.Space.s3) {
                switch item.sensitivity {
                case .security(let name): OrbeBadge(ton: .alerte, text: "Sécurité · \(name)").lineLimit(1)
                case .managed: OrbeBadge(ton: .alerte, text: "Géré par MDM").lineLimit(1)
                case .none: EmptyView()
                }
                if case .none(let reason) = item.action {
                    Text(reason).orbe(.texteS, Orbe.texte2).lineLimit(1).help(reason)
                } else if let label = item.label {
                    Text(label).orbe(.texteS, Orbe.texte2).lineLimit(1).truncationMode(.middle)
                }
            }
        }
    }

    @ViewBuilder
    private var stateBadge: some View {
        if item.pid != nil {
            OrbeBadge(ton: .hausse, text: item.pid.map { "En cours · PID \($0)" } ?? "En cours")
        } else if item.disabledByMultitool {
            OrbeBadge(ton: .info, text: "Coupé par Multitool")
        } else if item.isOrphan {
            OrbeBadge(ton: .alerte, text: "Orphelin")
        } else if item.isDisabled {
            OrbeBadge(ton: .neutre, text: "Désactivé")
        } else {
            OrbeBadge(ton: .neutre, text: "Arrêté")
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        switch item.action {
        case .disable:
            Button("Désactiver", action: act).buttonStyle(OrbeButtonStyle(compact: true))
        case .enable:
            Button("Réactiver", action: act).buttonStyle(OrbeButtonStyle(compact: true))
        case .none(let reason):
            Color.clear.frame(height: 1).help(reason)
        }
    }

    // MARK: Details

    private var details: some View {
        VStack(alignment: .leading, spacing: Orbe.Space.s3) {
            if let label = item.label { detail("Label", label) }
            if let path = item.programPath { detail("Programme", path) }
            if let path = item.plistPath { detail("Plist", path) }
            if let pid = item.pid { detail("PID", String(pid)) }
            if let runs = item.runs { detail("Lancements", String(runs)) }
            if let code = item.lastExitCode { detail("Dernier code de sortie", code) }
            if let date = item.installedAt { detail("Installé le", Self.date.string(from: date)) }
            if case .none(let reason) = item.action { detail("Action", reason) }
            StartupUsageView(pid: item.pid, isLoaded: item.isLoaded)
                .padding(.top, Orbe.Space.s2)
            HStack(spacing: Orbe.Space.s3) {
                if let path = revealPath {
                    Button("Afficher dans le Finder") { reveal(path) }.buttonStyle(OrbeButtonStyle(compact: true))
                }
                if let plist = item.plistPath, FileManager.default.fileExists(atPath: plist) {
                    Button("Ouvrir le plist") { NSWorkspace.shared.open(URL(fileURLWithPath: plist)) }
                        .buttonStyle(OrbeButtonStyle(compact: true))
                }
            }
            .padding(.top, Orbe.Space.s2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 62)
        .padding(.trailing, Orbe.Densite.padPanneau)
        .padding(.bottom, Orbe.Space.s4)
    }

    private func detail(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Orbe.Space.s4) {
            Text(title).orbe(.texteS, Orbe.texte2).frame(width: 160, alignment: .leading)
            Text(value).orbe(.donnee).textSelection(.enabled)
                .lineLimit(2).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The program when it still exists on disk, else the plist.
    private var revealPath: String? {
        let fileManager = FileManager.default
        if let program = item.programPath, fileManager.fileExists(atPath: program) { return program }
        if let plist = item.plistPath, fileManager.fileExists(atPath: plist) { return plist }
        return nil
    }

    @ViewBuilder
    private var menu: some View {
        if let program = item.programPath { pathMenu(program) }
        if let plist = item.plistPath, plist != item.programPath { pathMenu(plist) }
    }

    private static let date: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.dateStyle = .long
        formatter.timeStyle = .short
        return formatter
    }()
}

// MARK: - Icons

/// Icons of the apps behind the items, read once per path.
@MainActor
private enum StartupIcons {
    private static var cache: [String: NSImage] = [:]
    private static let generic = NSWorkspace.shared.icon(for: .unixExecutable)

    static func icon(for item: StartupItem) -> NSImage {
        guard let path = item.appPath, FileManager.default.fileExists(atPath: path) else { return generic }
        if let icon = cache[path] { return icon }
        let icon = NSWorkspace.shared.icon(forFile: path)
        cache[path] = icon
        return icon
    }
}

// MARK: - Preview

#if DEBUG
struct StartupView_Previews: PreviewProvider {
    private static func sample(_ id: String, _ kind: StartupKind, _ name: String, _ publisher: String,
                               pid: Int32? = nil, apple: Bool = false, orphan: Bool = false,
                               disabled: Bool = false, byMultitool: Bool = false,
                               sensitivity: StartupSensitivity = .none,
                               action: StartupAction = .disable) -> StartupItem {
        StartupItem(id: id, kind: kind, label: "com.example.\(id)", name: name, publisher: publisher,
                    appPath: nil, programPath: "/Applications/\(name).app/Contents/MacOS/\(name)",
                    plistPath: "/Library/LaunchAgents/com.example.\(id).plist",
                    isApple: apple, isOrphan: orphan, isDisabled: disabled || byMultitool,
                    isLoaded: pid != nil, pid: pid, runs: pid == nil ? 0 : 3, lastExitCode: "0",
                    installedAt: Date(timeIntervalSinceNow: -86_400 * 40),
                    sensitivity: sensitivity, disabledByMultitool: byMultitool, action: action)
    }

    static var previews: some View {
        StartupView(previewItems: [
            sample("keystone", .userAgent, "Mise à jour Google", "Google LLC", pid: 412),
            sample("chrome", .appAgent, "Google Chrome", "Google LLC", disabled: true),
            sample("cylance", .globalAgent, "Cylance", "BlackBerry", pid: 301, sensitivity: .security("Cylance")),
            sample("mdm", .backgroundItem, "Profil entreprise", "Contoso", sensitivity: .managed),
            sample("old", .userAgent, "Outil disparu", "Inconnu", orphan: true),
            sample("vpn", .daemon, "Service VPN", "Acme", pid: 90, action: .disable),
            sample("cut", .loginItem, "Raccourcis", "Maxime Studio", byMultitool: true, action: .enable),
            sample("apple", .daemon, "Apple Push", "Apple", pid: 55, apple: true,
                   action: .none("Demande le mot de passe, au lot suivant.")),
        ])
        .frame(width: 820, height: 640)
        .background(Orbe.fond)
        .preferredColorScheme(.dark)
    }
}
#endif
