import AppKit
import SwiftUI

/// « Partager des apps »: a floating window, centered on the screen under the pointer,
/// with a tile per app that has a window (the list of the pane, Multitool excepted).
/// The apps chosen the last time are checked again. « Partager » saves the choice and
/// starts the share of these apps, followed by focus.
@MainActor
final class AppPicker: NSObject, NSWindowDelegate {
    static let shared = AppPicker()
    static let title = "Partager des apps"

    private var panel: NSPanel?

    func show() {
        if let panel {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            return
        }
        let settings = Settings.shared
        let apps = RegionShareApps.withWindows()
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        // Only the apps listed: an app checked last time and gone now is not shared unseen.
        let listed = Set(apps.map(\.bundleID))
        let model = AppPickerModel(apps: apps, checked: Set(settings.regionShareFocusApps).intersection(listed))
        let view = AppPickerView(model: model,
                                 onCancel: { [weak self] in self?.close() },
                                 onShare: { [weak self] chosen in self?.share(chosen, order: apps) })
        let host = NSHostingController(rootView: view)
        host.sizingOptions = .preferredContentSize
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: host.view.fittingSize),
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.title = Self.title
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
            Text("Cochez les apps à partager. La scène montre la fenêtre active de l'une d'elles, où qu'elle soit, et garde la dernière quand une autre app passe devant.")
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
                Button("Partager") { onShare(model.checked) }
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
