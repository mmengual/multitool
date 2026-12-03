import SwiftUI

/// The "Consommation" block of an expanded Startup row: the service's process
/// and its descendants, read from the monitor's samples (docs/startup-lot2-brief.md, 3.4).
struct StartupUsageView: View {
    let pid: Int32?
    let isLoaded: Bool
    @ObservedObject private var monitor = ResourceMonitor.shared

    var body: some View {
        VStack(alignment: .leading, spacing: Orbe.Space.s3) {
            Text("Consommation").orbe(.texteS, Orbe.texte2)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var content: some View {
        if !isLoaded || pid == nil {
            message("À l'arrêt")
        } else if let pid, let usage = StartupUsage.usage(rootPID: pid, rows: monitor.groups.flatMap(\.processes)) {
            if usage.unreadable >= usage.processCount {
                message("Illisible sans le helper privilégié")
            } else {
                line("Processeur", Format.percent(usage.cpu))
                line("Mémoire", Format.bytes(usage.memory))
                line("Énergie", Format.watts(usage.energy))
                line("Disque", "\(Format.rate(usage.diskRead)) en lecture · \(Format.rate(usage.diskWrite)) en écriture")
                line("Réseau", "\(Format.rate(usage.netIn)) en entrée · \(Format.rate(usage.netOut)) en sortie")
                line("Processus", String(usage.processCount))
                if usage.unreadable > 0 {
                    let plural = usage.unreadable > 1
                    Text("\(usage.unreadable) processus illisible\(plural ? "s" : "") sans le helper")
                        .orbe(.texteS, Orbe.texte2)
                }
            }
        } else {
            message("Mesure en cours")
        }
    }

    private func message(_ text: String) -> some View {
        Text(text).orbe(.texteS, Orbe.texte2)
    }

    private func line(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Orbe.Space.s4) {
            Text(title).orbe(.texteS, Orbe.texte2).frame(width: 160, alignment: .leading)
            Text(value).orbe(.donnee)
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
