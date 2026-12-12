import AppKit
import Combine
import SwiftUI

/// « Partager des apps »: a floating window, centered on the screen under the pointer,
/// with a tile per app that has a window (the list of the pane, Multitool excepted).
/// `.start`: the apps chosen the last time are checked again, « Partager » saves the
/// choice and starts the share of these apps, followed by focus. `.edit`, during a share
/// of apps: the apps of the share are checked, « Appliquer » changes the list without
/// stopping the share.
@MainActor
final class AppPicker: NSObject, NSWindowDelegate {
    static let shared = AppPicker()
    static let title = "Partager des apps"
    static let editTitle = "Apps partagées"

    enum Mode: Equatable {
        case start
        case edit(current: Set<String>)
    }

    private var panel: NSPanel?
    private var mode: Mode?
    /// Closes the picker when the share it belongs to ends, or when a share starts.
    private var stateObserver: AnyCancellable?

    func show(mode: Mode = .start) {
        if let panel {
            // The same kind of picker comes in front, the other kind is replaced.
            if Self.sameKind(self.mode, mode) {
                NSApp.activate(ignoringOtherApps: true)
                panel.makeKeyAndOrderFront(nil)
                return
            }
            close()
        }
        let settings = Settings.shared
        var apps = RegionShareApps.withWindows()
        let checked: Set<String>
        switch mode {
        case .start:
            // Only the apps listed: an app checked last time and gone now is not shared unseen.
            checked = Set(settings.regionShareFocusApps).intersection(apps.map(\.bundleID))
        case .edit(let current):
            // A chosen app running without a window keeps its tile. One no longer running
            // has none, and leaves the list on « Appliquer ».
            for bundleID in current where !apps.contains(where: { $0.bundleID == bundleID }) {
                guard let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                    .first(where: { !$0.isTerminated }) else { continue }
                apps.append(RegionShareApp(bundleID: bundleID, name: running.localizedName ?? bundleID, running: true))
            }
            checked = current.intersection(apps.map(\.bundleID))
        }
        apps.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let model = AppPickerModel(apps: apps, checked: checked)
        let editing = mode != .start
        let view = AppPickerView(model: model, editing: editing,
                                 onCancel: { [weak self] in self?.close() },
                                 onShare: { [weak self] chosen in
                                     if editing { self?.apply(chosen) } else { self?.share(chosen, order: apps) }
                                 })
        let host = NSHostingController(rootView: view)
        host.sizingOptions = .preferredContentSize
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: host.view.fittingSize),
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.title = editing ? Self.editTitle : Self.title
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.backgroundColor = NSColor(Orbe.fond)
        panel.contentViewController = host
        panel.delegate = self
        let visible = CaptureEngine.targetScreen().visibleFrame
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: (visible.midX - size.width / 2).rounded(),
                                     y: (visible.midY - size.height / 2).rounded()))
        self.panel = panel
        self.mode = mode
        // @Published sends the new value before storing it: read from the event.
        stateObserver = RegionShareController.shared.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                MainActor.assumeIsolated { self?.shareStateChanged(state) }
            }
        // Keys (esc, return) go to the key window of the active app.
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        panel?.close()
    }

    func windowWillClose(_ notification: Notification) {
        panel?.delegate = nil
        panel = nil
        mode = nil
        stateObserver = nil
    }

    private static func sameKind(_ a: Mode?, _ b: Mode) -> Bool {
        switch (a, b) {
        case (.start, .start), (.edit, .edit): return true
        default: return false
        }
    }

    /// `.edit` closes when the share stops, `.start` when a share starts.
    private func shareStateChanged(_ state: RegionShareController.State) {
        switch (mode, state) {
        case (.edit, .sharing): return
        case (.edit, _): close()
        case (.start, .starting), (.start, .sharing): close()
        default: return
        }
    }

    private func apply(_ chosen: Set<String>) {
        guard !chosen.isEmpty else { return }
        close()
        RegionShareController.shared.updateFocusApps(chosen)
    }

    private func share(_ chosen: Set<String>, order: [RegionShareApp]) {
        guard !chosen.isEmpty else { return }
        Settings.shared.regionShareFocusApps = order.map(\.bundleID).filter(chosen.contains)
        close()
        Task { await RegionShareController.shared.startFocusShare(apps: chosen) }
    }
}

@MainActor
final class AppPickerModel: ObservableObject {
    let apps: [RegionShareApp]
    @Published var checked: Set<String>

    init(apps: [RegionShareApp], checked: Set<String>) {
        self.apps = apps
        self.checked = checked
    }

    func toggle(_ bundleID: String) {
        if checked.contains(bundleID) { checked.remove(bundleID) } else { checked.insert(bundleID) }
    }
}

struct AppPickerView: View {
    @ObservedObject var model: AppPickerModel
    /// During a share: « Appliquer » instead of « Partager ».
    var editing = false
    let onCancel: () -> Void
    let onShare: (Set<String>) -> Void
    /// False for the demo's drawing: `ImageRenderer` draws no scroll view.
    var scrolls = true

    private static let tile: CGFloat = 104
    private static let columns = 5

    private var rows: [[RegionShareApp]] {
        stride(from: 0, to: model.apps.count, by: Self.columns).map {
            Array(model.apps[$0..<min($0 + Self.columns, model.apps.count)])
        }
    }

    private var tiles: some View {
        VStack(alignment: .leading, spacing: Orbe.Space.s3) {
            ForEach(rows, id: \.first?.bundleID) { row in
                HStack(spacing: Orbe.Space.s3) {
                    ForEach(row) { app in
                        AppPickerTile(app: app, checked: model.checked.contains(app.bundleID)) {
                            model.toggle(app.bundleID)
                        }
                        .frame(width: Self.tile)
                    }
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Orbe.Space.s5) {
            Text(editing
                 ? "Cochez les apps à partager. Le partage continue. Si l'app montrée est décochée, la scène passe à la fenêtre la plus en avant des apps cochées, ou au noir."
                 : "Cochez les apps à partager. La scène montre la fenêtre active de l'une d'elles, où qu'elle soit, et garde la dernière quand une autre app passe devant.")
                .orbe(.texteS, Orbe.texte2)
                .fixedSize(horizontal: false, vertical: true)
            if model.apps.isEmpty {
                Text("Aucune app avec une fenêtre").orbe(.texte, Orbe.texte2)
                    .frame(maxWidth: .infinity, minHeight: Self.tile)
            } else if scrolls {
                ScrollView { tiles }
                    .frame(height: min(CGFloat(rows.count), 3.5) * (Self.tile + Orbe.Space.s3))
            } else {
                tiles
            }
            HStack(spacing: Orbe.Space.s3) {
                Text(compte(model.checked.count, "app cochée", "apps cochées")).orbe(.texteS, Orbe.texte2)
                Spacer()
                Button("Annuler", action: onCancel)
                    .buttonStyle(.orbe)
                    .keyboardShortcut(.cancelAction)
                Button(editing ? "Appliquer" : "Partager") { onShare(model.checked) }
                    .buttonStyle(.orbePlein)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.checked.isEmpty)
            }
        }
        .padding(Orbe.Densite.marge)
        .frame(width: CGFloat(Self.columns) * (Self.tile + Orbe.Space.s3) - Orbe.Space.s3 + 2 * Orbe.Densite.marge)
        .background(Orbe.fond)
        .preferredColorScheme(.dark)
        .tint(Orbe.accent)
    }
}

/// An app: its icon of 48 points, its name under it. Checked, it takes the accent.
private struct AppPickerTile: View {
    let app: RegionShareApp
    let checked: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: Orbe.Space.s3) {
                MenuBarAppIcon(bundleID: app.bundleID)
                    .frame(width: 48, height: 48)
                Text(app.name)
                    .orbe(.texteS, checked ? Orbe.texte : Orbe.texte2)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(Orbe.Space.s3)
            .background(background, in: RoundedRectangle(cornerRadius: Orbe.Rayon.m))
            .overlay(RoundedRectangle(cornerRadius: Orbe.Rayon.m)
                .strokeBorder(checked ? Orbe.accent : Orbe.filet, lineWidth: checked ? 2 : 1))
            .overlay(alignment: .topTrailing) {
                if checked {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Orbe.accent)
                        .padding(Orbe.Space.s2)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: Orbe.Rayon.m))
        }
        .buttonStyle(.plain)
        .focusable(false)
        .frame(height: 104)
        .onHover { hover = $0 }
        .animation(Orbe.animation(Orbe.Duree.rapide), value: hover)
        .animation(Orbe.animation(Orbe.Duree.instant), value: checked)
        .help(app.name)
    }

    private var background: Color {
        if checked { return Orbe.accent.opacity(Orbe.Etat.actif) }
        return hover ? Orbe.accent.opacity(Orbe.Etat.survol) : Orbe.surface
    }
}
