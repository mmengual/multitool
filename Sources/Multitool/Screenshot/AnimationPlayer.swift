import AVKit
import SwiftUI

/// "0:12": minutes and seconds, rounded to the second.
func animationDurationText(_ seconds: Double) -> String {
    let total = max(0, Int(seconds.rounded()))
    return "\(total / 60):" + String(format: "%02d", total % 60)
}

/// The selected animation, looping, with the inline controls of macOS.
struct AnimationPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.videoGravity = .resizeAspect
        view.showsFullScreenToggleButton = false
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player = nil
    }
}

/// What the save panel of 1 animation writes: the format, the GIF's width,
/// and the weight shown before the export.
@MainActor
final class AnimationExportChoice: ObservableObject {
    @Published var format: AnimationFormat {
        didSet {
            // GIF stays out of reach beyond the limit, whatever the control lets through.
            if format == .gif && !gifAllowed { format = .mp4; return }
            if format != oldValue { onFormatChange(format); refreshWeight() }
        }
    }
    @Published var gif: GIFOptions {
        didSet {
            // A width out of the budget stays out of reach too.
            if !gifWidths.contains(gif.widthFraction) { gif = oldValue; return }
            if gif != oldValue { refreshWeight() }
        }
    }
    /// "1,80 Mo", "≈ 12,0 Mo", "calcul…".
    @Published private(set) var weightText = ""
    /// The widths within `gifPixelBudget`, largest first.
    let gifWidths: [Double]
    /// false beyond `gifMaximumDuration`, or when no width fits the budget.
    let gifAllowed: Bool
    /// Why GIF is greyed, nil when it is offered.
    let gifNote: String?
    var onFormatChange: (AnimationFormat) -> Void = { _ in }

    private let movie: URL
    private let pixelWidth: Int
    private let pixelHeight: Int
    private let scale: Double
    private var estimates: [Double: Int64] = [:]
    private var estimate: Task<Void, Never>?
    /// Every estimate started, cancelled ones included: a cancelled one ends its
    /// current encoding first, and the export waits for it.
    private var startedEstimates: [Task<Void, Never>] = []

    init(item: CaptureItem, movie: URL) {
        let settings = Settings.shared
        self.movie = movie
        pixelWidth = item.pixelWidth
        pixelHeight = item.pixelHeight
        scale = item.scale
        // Unknown duration: not offered.
        let tooLong = item.duration.map { !AnimationExporter.gifDurationAllowed($0) } ?? false
        gifWidths = item.duration.map { duration in
            AnimationExporter.gifWidthFractions.filter {
                AnimationExporter.gifFitsBudget(pixelWidth: item.pixelWidth, pixelHeight: item.pixelHeight,
                                                scale: item.scale, duration: duration,
                                                options: GIFOptions(widthFraction: $0))
            }
        } ?? []
        gifAllowed = !tooLong && !gifWidths.isEmpty
        gifNote = tooLong ? "GIF limité à 60 secondes"
            : gifWidths.isEmpty ? "Animé trop long ou trop grand pour un GIF" : nil
        format = gifAllowed ? settings.screenshotAnimationFormat : .mp4
        // The saved width, else the largest one within the budget.
        let saved = settings.screenshotGIFWidth
        gif = GIFOptions(widthFraction: gifWidths.contains(saved) ? saved : gifWidths.first ?? saved)
        refreshWeight()
    }

    /// "1280 × 800 px", the GIF's size at this fraction.
    func pixelsText(_ fraction: Double) -> String {
        let size = AnimationExporter.gifPixelSize(pixelWidth: pixelWidth, pixelHeight: pixelHeight, scale: scale,
                                                  options: GIFOptions(widthFraction: fraction))
        return "\(Int(size.width)) × \(Int(size.height)) px"
    }

    /// The choice confirmed by the panel, kept for the next export. Only what
    /// the user could choose: a greyed GIF leaves the saved format alone.
    func remember() {
        guard gifAllowed else { return }
        let settings = Settings.shared
        settings.screenshotAnimationFormat = format
        if format == .gif { settings.screenshotGIFWidth = gif.widthFraction }
    }

    /// The panel closed: an estimate still running is dropped.
    func stop() {
        estimate?.cancel()
        estimate = nil
    }

    /// `stop()`, then waits until every estimate really ended: an encoding under
    /// way finishes before it sees the cancel, and would double the GIF export's peak.
    func finish() async {
        stop()
        let tasks = startedEstimates
        startedEstimates = []
        for task in tasks { await task.value }
    }

    private func refreshWeight() {
        estimate?.cancel()
        estimate = nil
        switch format {
        case .mp4:
            let size = (try? FileManager.default.attributesOfItem(atPath: movie.path)[.size] as? NSNumber)?
                .int64Value ?? 0
            weightText = Format.bytes(UInt64(max(0, size)))
        case .gif:
            let options = gif
            if let known = estimates[options.widthFraction] {
                weightText = "≈ " + Format.bytes(UInt64(max(0, known)))
                return
            }
            weightText = "calcul…"
            let movie = movie, scale = scale
            let task = Task { [weak self] in
                let bytes = try? await AnimationExporter.estimateGIFBytes(movie: movie, scale: scale, options: options)
                // An estimate overtaken by a newer choice is dropped.
                guard let self, !Task.isCancelled, self.format == .gif, self.gif == options else { return }
                if let bytes {
                    self.estimates[options.widthFraction] = bytes
                    self.weightText = "≈ " + Format.bytes(UInt64(max(0, bytes)))
                } else {
                    self.weightText = "inconnu"
                }
            }
            estimate = task
            startedEstimates.append(task)
        }
    }
}

/// The accessory view of the save panel of 1 animation.
struct AnimationExportOptions: View {
    @ObservedObject var choice: AnimationExportChoice

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: Orbe.Space.s4, verticalSpacing: Orbe.Space.s3) {
            GridRow {
                Text("Format").orbe(.texteS, Orbe.texte2)
                HStack(spacing: Orbe.Space.s4) {
                    OrbeSegmented(selection: $choice.format, options: [(.mp4, "MP4"), (.gif, "GIF")])
                        .disabled(!choice.gifAllowed)
                        .opacity(choice.gifAllowed ? 1 : 0.45)
                    if let note = choice.gifNote {
                        Text(note).orbe(.texteS, Orbe.texte2)
                    }
                }
            }
            GridRow {
                Text("Largeur").orbe(.texteS, Orbe.texte2)
                OrbeMenuPicker(selection: $choice.gif.widthFraction,
                               options: AnimationExporter.gifWidthFractions.map { fraction in
                                   (fraction, "\(Int((fraction * 100).rounded())) % · \(choice.pixelsText(fraction))")
                               },
                               disabled: Set(AnimationExporter.gifWidthFractions.filter {
                                   !choice.gifWidths.contains($0)
                               }))
                    .disabled(choice.format != .gif)
                    .opacity(choice.format == .gif ? 1 : 0.45)
            }
            GridRow {
                Text(choice.format == .gif ? "Poids estimé" : "Poids").orbe(.texteS, Orbe.texte2)
                Text(choice.weightText).orbe(.donnee)
            }
        }
        .padding(.horizontal, Orbe.Densite.padPanneau)
        .padding(.vertical, Orbe.Space.s4)
        .frame(width: 460, alignment: .leading)
        .preferredColorScheme(.dark)
        .tint(Orbe.accent)
    }
}
