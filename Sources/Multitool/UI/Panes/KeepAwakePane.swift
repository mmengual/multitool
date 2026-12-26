import SwiftUI

/// The module's state in French, for the pane, the popover and the menu bar icon.
@MainActor
enum KeepAwakeStatus {
    static func text(_ state: KeepAwake.State) -> String {
        switch state {
        case .off: return "Le Mac se met en veille normalement"
        case .active: return "Le Mac reste éveillé, écran allumé"
        case .pausedLowBattery: return "En pause : batterie à \(KeepAwake.minimumCharge) % ou moins"
        case .failed: return "Refusé par macOS"
        }
    }

    static func power(_ power: PowerSource) -> String {
        let source = power.onBattery ? "Sur batterie" : "Sur secteur"
        return power.charge.map { "\(source), \($0) %" } ?? source
    }
}

struct KeepAwakePane: View {
    @ObservedObject private var keepAwake = KeepAwake.shared

    var body: some View {
        PaneForm {
            OrbeSection(title: "État",
                        note: "Tant que l'anti-veille est active, la session reste ouverte à quiconque passe devant l'écran. ⌃⌘Q la verrouille à la main, sans arrêter ce qui tourne.") {
                OrbeRow(title: KeepAwakeStatus.text(keepAwake.state), icon: "cup.and.saucer") {
                    OrbeBadge(ton: ton, text: badge)
                }
                OrbeFilet()
                OrbeRow(title: "Alimentation", icon: keepAwake.power.onBattery ? "battery.50percent" : "powerplug") {
                    Text(KeepAwakeStatus.power(keepAwake.power)).orbe(.texteS, Orbe.texte2)
                }
            }

            OrbeSection(title: "Fonctionnement") {
                OrbeRow(title: "Capot ouvert",
                        detail: "Ni veille, ni écran éteint, ni verrouillage par inactivité.")
                OrbeFilet()
                OrbeRow(title: "Capot fermé",
                        detail: "Le Mac se met en veille, même avec l'anti-veille active, sauf sur secteur avec un écran externe.")
                OrbeFilet()
                OrbeRow(title: "Sur batterie",
                        detail: "L'anti-veille continue jusqu'à \(KeepAwake.minimumCharge) %. Le Mac retrouve alors sa veille normale, et l'anti-veille reprend dès qu'il est rebranché.")
            }
        }
    }

    private var badge: String {
        switch keepAwake.state {
        case .off: return "Désactivée"
        case .active: return "Active"
        case .pausedLowBattery: return "En pause"
        case .failed: return "Erreur"
        }
    }

    private var ton: OrbeBadge.Ton {
        switch keepAwake.state {
        case .off: return .neutre
        case .active: return .hausse
        case .pausedLowBattery: return .alerte
        case .failed: return .baisse
        }
    }
}
