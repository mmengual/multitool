import AppKit
import SwiftUI

struct ScreenshotPane: View {
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var store = CaptureStore.shared
    @State private var screenRecording = Permissions.screenRecording
    @State private var heldByMacOS: Set<String> = []
    @State private var confirmClear = false

    var body: some View {
        PaneForm {
            OrbeSection(title: "Raccourcis",
                        note: "Un raccourci que macOS garde ne parvient pas à Multitool. Libérez-le dans Réglages Système, Clavier, Raccourcis clavier, Captures d'écran.") {
                shortcutRow("Plein écran", id: "full", combo: $settings.screenshotFullScreenHotKey)
                OrbeFilet()
                shortcutRow("Zone", id: "region", combo: $settings.screenshotRegionHotKey)
                OrbeFilet()
                shortcutRow("Enregistrer une zone", id: "record", combo: $settings.screenshotRecordHotKey)
                OrbeFilet()
                shortcutRow("Ouvrir la galerie", id: "gallery", combo: $settings.screenshotGalleryHotKey)
            }

            OrbeSection(title: "Conservation",
                        note: "Les captures épinglées ne sont jamais supprimées automatiquement.") {
                OrbeRow(title: "Supprimer après") {
                    OrbeMenuPicker(selection: $settings.screenshotRetentionDays,
                                   options: [(1, "1 jour"), (7, "7 jours"), (30, "30 jours"),
                                             (90, "90 jours"), (0, "Jamais")])
                }
                OrbeFilet()
                OrbeRow(title: "Place maximale",
                        detail: "Les plus anciennes captures non épinglées partent en premier.") {
                    OrbeMenuPicker(selection: $settings.screenshotMaxGigabytes,
                                   options: [(1, "1 Go"), (2, "2 Go"), (5, "5 Go"),
                                             (10, "10 Go"), (0, "Sans limite")])
                }
            }

            OrbeSection(title: "Galerie") {
                OrbeRow(title: compte(store.items.count, "capture"),
                        detail: "\(Format.bytes(UInt64(max(0, usedBytes)))) sur le disque") {
                    Button("Ouvrir la galerie") { ScreenshotModule.shared.openGallery() }
                        .buttonStyle(.orbePlein)
                }
                OrbeFilet()
                OrbeRow(title: "Vider la galerie",
                        detail: confirmClear
                            ? "Supprimer \(compte(unpinned.count, "capture non épinglée")) ? Les épinglées restent."
                            : "Supprime les captures non épinglées.") {
                    if confirmClear {
                        Button("Supprimer") { store.delete(unpinned); confirmClear = false }
                            .buttonStyle(.orbeDanger)
                        Button("Annuler") { confirmClear = false }.buttonStyle(.orbeDiscret)
                    } else {
                        Button("Vider la galerie") { confirmClear = true }
                            .buttonStyle(.orbeDanger)
                            .disabled(unpinned.isEmpty)
                    }
                }
            }

            OrbeSection(title: "Autorisation") {
                OrbeRow(title: "Enregistrement de l'écran",
                        detail: screenRecording ? nil : "Sans elle, Multitool ne peut pas capturer l'écran.") {
                    OrbeBadge(ton: screenRecording ? .hausse : .alerte,
                              text: screenRecording ? "Autorisé" : "Non autorisé")
                    if !screenRecording {
                        Button("Autoriser", action: Permissions.openScreenRecordingSettings)
                            .buttonStyle(.orbePlein)
                    }
                }
            }
        }
        .refreshEverySecond {
            screenRecording = Permissions.screenRecording
            refreshHeld()
        }
        .onChange(of: settings.screenshotFullScreenHotKey) { _, _ in refreshHeld() }
        .onChange(of: settings.screenshotRegionHotKey) { _, _ in refreshHeld() }
        .onChange(of: settings.screenshotGalleryHotKey) { _, _ in refreshHeld() }
        .onChange(of: settings.screenshotRecordHotKey) { _, _ in refreshHeld() }
    }

    private var unpinned: [CaptureItem] { store.items.filter { !$0.pinned } }
    private var usedBytes: Int64 { store.items.reduce(Int64(0)) { $0 + $1.byteSize } }

    /// One shortcut line, with the macOS warning under it when the combination is still held.
    @ViewBuilder
    private func shortcutRow(_ title: String, id: String, combo: Binding<KeyCombo?>) -> some View {
        OrbeRow(title: title) { HotKeyRecorder(combo: combo) }
        if heldByMacOS.contains(id) {
            OrbeRow(title: "macOS garde ce raccourci : Multitool ne le recevra pas.") {
                Button("Ouvrir Réglages Système", action: Permissions.openKeyboardSettings)
                    .buttonStyle(.orbe)
            }
        }
    }

    /// Reads the macOS shortcut table again: the user may have freed a combination.
    private func refreshHeld() {
        let shortcuts: [(String, KeyCombo?)] = [
            ("full", settings.screenshotFullScreenHotKey),
            ("region", settings.screenshotRegionHotKey),
            ("record", settings.screenshotRecordHotKey),
            ("gallery", settings.screenshotGalleryHotKey),
        ]
        var held: Set<String> = []
        for (id, combo) in shortcuts {
            if let combo, SystemShortcuts.isHeldByMacOS(combo) { held.insert(id) }
        }
        if held != heldByMacOS { heldByMacOS = held }
    }
}
