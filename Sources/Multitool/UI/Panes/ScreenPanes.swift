import AppKit
import SwiftUI

struct WindowMoverPane: View {
    @ObservedObject private var settings = Settings.shared

    var body: some View {
        PaneForm {
            OrbeSection(title: "Geste",
                        note: "Maintenez les touches choisies, puis glissez avec le bouton de souris associé n'importe où dans une fenêtre. Un même bouton ne sert qu'à une action.") {
                OrbeRow(title: "Touches à maintenir") {
                    HStack(spacing: Orbe.Space.s2) {
                        chip(.ctrl, "⌃")
                        chip(.option, "⌥")
                        chip(.shift, "⇧")
                        chip(.cmd, "⌘")
                    }
                }
                OrbeFilet()
                OrbeRow(title: "Déplacer", icon: "arrow.up.and.down.and.arrow.left.and.right") {
                    buttonPicker(button: $settings.moveButton, other: $settings.resizeButton)
                }
                OrbeFilet()
                OrbeRow(title: "Redimensionner", icon: "arrow.up.left.and.arrow.down.right") {
                    buttonPicker(button: $settings.resizeButton, other: $settings.moveButton)
                }
            }
            .disabled(!settings.windowMoverEnabled)
            .opacity(settings.windowMoverEnabled ? 1 : 0.55)
        }
    }

    private func chip(_ mask: ModifierMask, _ symbol: String) -> some View {
        let isOn = settings.windowMoverModifiers.contains(mask)
        return Button {
            if isOn { settings.windowMoverModifiers.remove(mask) } else { settings.windowMoverModifiers.insert(mask) }
        } label: {
            Text(symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isOn ? Orbe.surAccent : Orbe.texte2)
                .frame(width: 32, height: 28)
                .background(isOn ? Orbe.accent : .clear, in: RoundedRectangle(cornerRadius: Orbe.Rayon.xs))
                .overlay(RoundedRectangle(cornerRadius: Orbe.Rayon.xs)
                    .strokeBorder(isOn ? .clear : Orbe.filetFort, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .animation(Orbe.animation(Orbe.Duree.rapide), value: isOn)
    }

    private func buttonPicker(button: Binding<MouseButton>, other: Binding<MouseButton>) -> some View {
        OrbeSegmented(selection: Binding(
            get: { button.wrappedValue },
            set: { value in
                if value != .unset, other.wrappedValue == value { other.wrappedValue = .unset }
                button.wrappedValue = value
            }
        ), options: [(.unset, "Aucun"), (.left, "Clic gauche"), (.right, "Clic droit")])
    }
}

struct RegionSharePane: View {
    @ObservedObject private var share = RegionShareController.shared
    @ObservedObject private var settings = Settings.shared
    @State private var screenRecording = Permissions.screenRecording
    @State private var accessibility = Permissions.accessibility
    /// Read at the opening and at each app launched or quit, not continuously.
    @State private var apps: [RegionShareApp] = []

    private static let shareNote = "« Partager des apps » : cochez des apps, la scène « \(ShareWindowController.title) » montre la fenêtre active de l'une d'elles, où qu'elle soit à l'écran. Quand une autre app passe devant, la scène garde la dernière fenêtre, en direct. Les menus déroulants et les info-bulles n'apparaissent pas dans ce mode. « Apps » change les apps partagées sans arrêter le partage. « Partager une zone » : tracez une zone sur l'écran sous le pointeur, Multitool la diffuse dans la scène. Dans Meet, Teams ou Zoom, partagez une fenêtre puis cliquez « \(ShareWindowController.title) ». Garée au bord de l'écran, la scène reste partagée. Réduite, elle passe derrière les autres fenêtres et reste partagée : une petite fenêtre témoin, que l'on déplace à la souris, montre ce que voient les participants, et un clic dessus ramène la scène devant."

    private static let appsNote = "Pour le partage d'une zone. Interrupteur allumé : seules les fenêtres des apps cochées apparaissent, à leur place, le reste de la zone en noir. Une app non cochée passée devant n'apparaît pas. Sans app cochée qui ait une fenêtre, l'image est noire. Éteint : toute la zone est partagée, la liste reste retenue. Multitool n'apparaît jamais. Une web app installée depuis Chrome (Meet, par exemple) a sa propre ligne, distincte de Chrome. Un changement s'applique au partage en cours."

    private var isSharing: Bool {
        if case .sharing = share.state { return true }
        return false
    }

    var body: some View {
        PaneForm {
            OrbeSection(title: "Partage", note: Self.shareNote) {
                OrbeRow(title: share.isFocusShare ? "Apps partagées" : share.source == nil ? "État" : "Zone partagée") {
                    OrbeBadge(ton: RegionShareStatus.ton(share), text: RegionShareStatus.text(share))
                    RegionShareAppsButton()
                    RegionShareButton()
                }
                if case .sharing = share.state {
                    OrbeFilet()
                    OrbeRow(title: "Scène") {
                        RegionShareSceneButton(withPark: true)
                    }
                    OrbeFilet(inset: 0)
                    SampleBufferPreviewView(publisher: share.framePublisher.eraseToAnyPublisher(),
                                            latest: { share.latestFrame },
                                            centersContent: share.isFocusShare)
                        .frame(height: 220)
                        .clipShape(RoundedRectangle(cornerRadius: Orbe.Rayon.m))
                        .padding(Orbe.Space.s4)
                }
            }

            OrbeSection(title: "Apps partagées", note: Self.appsNote) {
                OrbeRow(title: "Limiter aux apps cochées",
                        detail: settings.regionShareAppsOnly ? "Seules les apps cochées apparaissent" : "Toute la zone est partagée") {
                    OrbeSwitch(isOn: $settings.regionShareAppsOnly)
                }
                if isSharing, let summary = share.filterSummary {
                    OrbeFilet()
                    OrbeRow(title: "Dans l'image") {
                        OrbeBadge(ton: summary == .nothing ? .alerte : .info, text: RegionShareStatus.text(summary))
                    }
                }
                let rows = RegionShareApps.rows(apps, checked: settings.regionShareApps)
                Group {
                    if rows.isEmpty {
                        OrbeFilet()
                        OrbeRow(title: "Aucune app avec une fenêtre")
                    }
                    ForEach(rows) { app in
                        OrbeFilet()
                        RegionShareAppRow(app: app, isOn: Binding(
                            get: { settings.regionShareApps.contains(app.bundleID) },
                            set: { on in
                                settings.regionShareApps.removeAll { $0 == app.bundleID }
                                if on { settings.regionShareApps.append(app.bundleID) }
                            }))
                    }
                }
                .disabled(!settings.regionShareAppsOnly)
                .opacity(settings.regionShareAppsOnly ? 1 : 0.55)
            }

            OrbeSection(title: "Image",
                        note: "La hauteur maximale fixe la résolution reçue par les participants. 30 images par seconde rendent une vidéo plus fluide et consomment davantage. Un changement s'applique au partage en cours.") {
                OrbeRow(title: "Images par seconde") {
                    OrbeSegmented(selection: $settings.regionShareFPS,
                                  options: Settings.regionShareFPSChoices.map { ($0, "\($0)") })
                }
                OrbeFilet()
                OrbeRow(title: "Hauteur maximale") {
                    OrbeSegmented(selection: $settings.regionShareMaxHeight,
                                  options: Settings.regionShareMaxHeightChoices.map { ($0, $0 > 0 ? "\($0) px" : "Écran") })
                }
            }

            OrbeSection(title: "Autorisation") {
                OrbeRow(title: "Enregistrement de l'écran") {
                    OrbeBadge(ton: screenRecording ? .hausse : .alerte,
                              text: screenRecording ? "Autorisé" : "Non autorisé")
                    if !screenRecording {
                        Button("Autoriser", action: Permissions.openScreenRecordingSettings)
                            .buttonStyle(.orbePlein)
                    }
                }
                OrbeFilet()
                OrbeRow(title: "Accessibilité",
                        detail: accessibility ? "« Partager des apps » suit aussi le passage d'une fenêtre à l'autre dans la même app"
                            : "Sans elle, « Partager des apps » suit le passage d'une app à l'autre, pas d'une fenêtre à l'autre dans la même app") {
                    OrbeBadge(ton: accessibility ? .hausse : .alerte,
                              text: accessibility ? "Autorisé" : "Non autorisé")
                    if !accessibility {
                        Button("Autoriser", action: Permissions.openAccessibilitySettings)
                            .buttonStyle(.orbePlein)
                    }
                }
            }
        }
        .refreshEverySecond {
            screenRecording = Permissions.screenRecording
            accessibility = Permissions.accessibility
        }
        .onAppear { apps = RegionShareApps.withWindows() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            apps = RegionShareApps.withWindows()
            // A launched app opens its first window a moment later.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { apps = RegionShareApps.withWindows() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            apps = RegionShareApps.withWindows()
        }
    }
}

/// An app the share can be reduced to.
struct RegionShareApp: Identifiable, Equatable {
    let bundleID: String
    let name: String
    let running: Bool
    var id: String { bundleID }
}

enum RegionShareApps {
    /// Running apps with a window of the normal level, Multitool excepted. An app of the
    /// Dock counts with a minimized window or one on another Space. A menu bar app only
    /// with a window on screen: agents keep hidden windows (seen with VPN clients).
    @MainActor
    static func withWindows() -> [RegionShareApp] {
        let infos = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
            as? [[CFString: Any]] ?? []
        var windowed = Set<pid_t>()
        var onScreen = Set<pid_t>()
        for info in infos where info[kCGWindowLayer] as? Int == 0 {
            guard let pid = (info[kCGWindowOwnerPID] as? NSNumber)?.int32Value,
                  (info[kCGWindowAlpha] as? Double ?? 1) > 0,
                  let bounds = (info[kCGWindowBounds] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }),
                  // Helper windows of a few points are not what a user shares.
                  bounds.width >= 40, bounds.height >= 40
            else { continue }
            windowed.insert(pid)
            if info[kCGWindowIsOnscreen] as? Bool == true { onScreen.insert(pid) }
        }
        let ours = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        return windowed.compactMap { pid -> RegionShareApp? in
            guard let app = NSRunningApplication(processIdentifier: pid),
                  app.activationPolicy == .regular || (app.activationPolicy == .accessory && onScreen.contains(pid)),
                  let bundleID = app.bundleIdentifier, bundleID != ours, seen.insert(bundleID).inserted
            else { return nil }
            return RegionShareApp(bundleID: bundleID, name: app.localizedName ?? bundleID, running: true)
        }
    }

    /// The apps with a window, and the checked apps not running, by name.
    @MainActor
    static func rows(_ apps: [RegionShareApp], checked: [String]) -> [RegionShareApp] {
        var result = apps
        for bundleID in checked where !result.contains(where: { $0.bundleID == bundleID }) {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
            let name = running?.localizedName
                ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.deletingPathExtension().lastPathComponent
                ?? bundleID
            result.append(RegionShareApp(bundleID: bundleID, name: name, running: running != nil))
        }
        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// One app: its icon, its name, and its switch. Grayed when it is not running.
private struct RegionShareAppRow: View {
    let app: RegionShareApp
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: Orbe.Densite.ecart) {
            MenuBarAppIcon(bundleID: app.bundleID)
                .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: Orbe.Space.s1) {
                Text(app.name).orbe(.texte)
                if !app.running {
                    Text("App non lancée").orbe(.texteS, Orbe.texte2)
                }
            }
            .opacity(app.running ? 1 : 0.55)
            Spacer(minLength: Orbe.Space.s3)
            OrbeSwitch(isOn: $isOn)
        }
        .frame(minHeight: Orbe.Densite.ligne)
        .padding(.horizontal, Orbe.Densite.padPanneau)
        .padding(.vertical, Orbe.Space.s3)
    }
}

/// During a share: tucks the scene behind the other windows, or brings it back in front.
/// `withPark`, in the pane: also parks it at the screen's edge, or tucks it once parked.
/// Used by the pane and the popover.
struct RegionShareSceneButton: View {
    @ObservedObject private var share = RegionShareController.shared
    var compact = false
    var withPark = false

    var body: some View {
        if share.scenePlace == .front {
            Button("Réduire") { share.tuckScene() }
                .buttonStyle(OrbeButtonStyle(variante: .contour, compact: compact))
        } else {
            Button("Montrer la scène") { share.showScene() }
                .buttonStyle(OrbeButtonStyle(variante: .contour, compact: compact))
        }
        if withPark {
            if share.scenePlace == .parked {
                Button("Réduire") { share.tuckScene() }
                    .buttonStyle(OrbeButtonStyle(variante: .contour, compact: compact))
            } else {
                Button("Garer la scène") { share.parkScene() }
                    .buttonStyle(OrbeButtonStyle(variante: .contour, compact: compact))
            }
        }
    }
}

/// During a share of apps: reopens the picker on the apps of the share, to change them
/// without stopping it. Used by the pane and the popover.
struct RegionShareAppsButton: View {
    @ObservedObject private var share = RegionShareController.shared
    var compact = false

    var body: some View {
        if case .sharing = share.state, case .focus(let apps) = share.source {
            Button("Apps") { AppPicker.shared.show(mode: .edit(current: apps)) }
                .buttonStyle(OrbeButtonStyle(variante: .contour, compact: compact))
        }
    }
}

/// Start, cancel or stop, depending on the share state. Used by the pane and the popover.
struct RegionShareButton: View {
    @ObservedObject private var share = RegionShareController.shared
    var compact = false

    var body: some View {
        switch share.state {
        case .idle, .error:
            RegionShareStartButtons(compact: compact)
        case .selecting:
            Button("Annuler") { share.cancelSelection() }
                .buttonStyle(OrbeButtonStyle(variante: .discret, compact: compact))
        case .starting:
            ProgressView().controlSize(.small)
        case .sharing:
            Button("Arrêter") { Task { await share.stop() } }
                .buttonStyle(OrbeButtonStyle(variante: .danger, compact: compact))
        }
    }
}

/// The 2 ways to start a share. Used by the pane and the popover.
struct RegionShareStartButtons: View {
    @ObservedObject private var share = RegionShareController.shared
    var compact = false

    var body: some View {
        Button("Partager des apps") { AppPicker.shared.show() }
            .buttonStyle(OrbeButtonStyle(variante: .contour, compact: compact))
        Button("Partager une zone") { share.startSelection() }
            .buttonStyle(OrbeButtonStyle(variante: .contour, compact: compact))
    }
}

enum RegionShareStatus {
    @MainActor
    static func text(_ share: RegionShareController) -> String {
        switch share.state {
        case .idle: return "Aucun partage"
        case .selecting: return "Tracez un rectangle, esc pour annuler"
        case .starting: return "Démarrage de la capture"
        case .sharing:
            if case .focus(let apps) = share.source {
                return (share.focusShownApp ?? "Image noire") + ", parmi " + compte(apps.count, "app")
            }
            if let r = share.currentRegion { return "\(Int(r.width)) × \(Int(r.height)) en cours" }
            return "En cours"
        case .error(let message): return message
        }
    }

    /// What the filter posted on the running stream shows.
    static func text(_ summary: RegionShareController.FilterSummary) -> String {
        switch summary {
        case .wholeRegion: return "Toute la zone"
        case .apps(let n): return compte(n, "app")
        case .nothing: return "Aucune app à montrer : image noire"
        }
    }

    /// The choice in the settings, outside a share.
    static func choiceText(_ settings: Settings) -> String {
        guard settings.regionShareAppsOnly else { return "Toute la zone" }
        let n = settings.regionShareApps.count
        return n == 0 ? "Limité, aucune app cochée : image noire" : "Limité à " + compte(n, "app cochée", "apps cochées")
    }

    @MainActor
    static func ton(_ share: RegionShareController) -> OrbeBadge.Ton {
        switch share.state {
        case .sharing: return .hausse
        case .selecting, .starting: return .info
        case .error: return .baisse
        case .idle: return .neutre
        }
    }
}
