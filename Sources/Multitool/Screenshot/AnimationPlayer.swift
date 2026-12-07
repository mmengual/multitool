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

/// What the save panel of 1 animation writes: the format, the GIF's width and
/// images per second, and the weight shown before the export. All of it on the
/// edited animation, montage applied.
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
            // A couple out of the budget stays out of reach too: back to the previous choice.
            if !gifCouples.contains(gif) { gif = oldValue; return }
            if gif != oldValue { refreshWeight() }
        }
    }
    /// "1,80 Mo", "≈ 12,0 Mo", "calcul…".
    @Published private(set) var weightText = ""
    /// The (width, step) couples within `gifPixelBudget`, computed at opening.
    let gifCouples: Set<GIFOptions>
    /// false beyond `gifMaximumDuration`, or when no couple fits the budget.
    let gifAllowed: Bool
    /// Why GIF is greyed, nil when it is offered.
    let gifNote: String?
    var onFormatChange: (AnimationFormat) -> Void = { _ in }

    private let item: CaptureItem
    private let movie: URL
    /// The montage the GIF is estimated and written with.
    let montage: AnimationMontage
    private let pixelWidth: Int
    private let pixelHeight: Int
    private let scale: Double
    private var estimates: [GIFOptions: Int64] = [:]
    private var estimate: Task<Void, Never>?
    /// Waits for the rendered movie of an edited animation, for its weight.
    private var movieWeight: Task<Void, Never>?
    /// Every estimate started, cancelled ones included: a cancelled one ends its
    /// current encoding first, and the export waits for it.
    private var startedEstimates: [Task<Void, Never>] = []

    /// `movie`: the recorded file. `montage`: the one the GIF is written with.
    init(item: CaptureItem, movie: URL, montage: AnimationMontage) {
        let settings = Settings.shared
        self.item = item
        self.movie = movie
        self.montage = montage
        pixelWidth = item.pixelWidth
        pixelHeight = item.pixelHeight
        scale = item.scale
        // Unknown duration: not offered.
        let edited = item.duration.map { montage.timeline(duration: $0).duration }
        let tooLong = edited.map { !AnimationExporter.gifDurationAllowed($0) } ?? false
        var couples: Set<GIFOptions> = []
        if let edited {
            for step in AnimationExporter.gifFrameSteps {
                for width in AnimationExporter.gifWidthFractions {
                    let options = GIFOptions(widthFraction: width, frameStep: step)
                    if AnimationExporter.gifFitsBudget(pixelWidth: item.pixelWidth, pixelHeight: item.pixelHeight,
                                                       scale: item.scale, duration: edited, options: options) {
                        couples.insert(options)
                    }
                }
            }
        }
        gifCouples = couples
        gifAllowed = !tooLong && !couples.isEmpty
        gifNote = tooLong ? "GIF limité à 60 secondes"
            : couples.isEmpty ? "Animé trop long ou trop grand pour un GIF" : nil
        format = gifAllowed ? settings.screenshotAnimationFormat : .mp4
        // The saved couple, else the largest width within the budget at the saved
        // step, else the finest step that lets a width fit, at its largest width.
        let saved = GIFOptions(widthFraction: settings.screenshotGIFWidth, frameStep: settings.screenshotGIFFrameStep)
        func largestWidth(_ step: Double) -> GIFOptions? {
            AnimationExporter.gifWidthFractions.lazy.map { GIFOptions(widthFraction: $0, frameStep: step) }
                .first { couples.contains($0) }
        }
        gif = couples.contains(saved) ? saved
            : largestWidth(saved.frameStep) ?? AnimationExporter.gifFrameSteps.lazy.compactMap(largestWidth).first ?? saved
        refreshWeight()
    }

    /// The widths that don't fit the budget at the current step: greyed in the menu.
    var disabledWidths: Set<Double> {
        Set(AnimationExporter.gifWidthFractions.filter {
            !gifCouples.contains(GIFOptions(widthFraction: $0, frameStep: gif.frameStep))
        })
    }

    /// The steps that don't fit the budget at the current width.
    var disabledSteps: Set<Double> {
        Set(AnimationExporter.gifFrameSteps.filter {
            !gifCouples.contains(GIFOptions(widthFraction: gif.widthFraction, frameStep: $0))
        })
    }

    /// "12,5": images per second of a step.
    static func imagesPerSecondText(_ step: Double) -> String {
        let value = 1 / step
        let rounded = (value * 10).rounded() / 10
        return rounded == rounded.rounded() ? "\(Int(rounded))" : String(format: "%.1f", rounded)
            .replacingOccurrences(of: ".", with: ",")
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
        if format == .gif {
            settings.screenshotGIFWidth = gif.widthFraction
            settings.screenshotGIFFrameStep = gif.frameStep
        }
    }

    /// The panel closed: an estimate still running is dropped.
    func stop() {
        estimate?.cancel()
        estimate = nil
        movieWeight?.cancel()
        movieWeight = nil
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
        movieWeight?.cancel()
        movieWeight = nil
        switch format {
        case .mp4:
            // An edited animation weighs its rendered movie: exact once it is written.
            let store = CaptureStore.shared
            guard !montage.isEmpty else { weightText = Self.weight(of: movie); return }
            if let ready = store.readyMovieURL(for: item) { weightText = Self.weight(of: ready); return }
            weightText = "calcul…"
            let item = item
            movieWeight = Task { [weak self] in
                let rendered = await store.editedMovieURL(for: item)
                guard let self, !Task.isCancelled, self.format == .mp4 else { return }
                self.weightText = rendered.map(Self.weight(of:)) ?? "inconnu"
            }
        case .gif:
            let options = gif
            if let known = estimates[options] {
                weightText = "≈ " + Format.bytes(UInt64(max(0, known)))
                return
            }
            weightText = "calcul…"
            let movie = movie, montage = montage, scale = scale
            let task = Task { [weak self] in
                let bytes = try? await AnimationExporter.estimateGIFBytes(movie: movie, montage: montage, scale: scale,
                                                                          options: options)
                // An estimate overtaken by a newer choice is dropped.
                guard let self, !Task.isCancelled, self.format == .gif, self.gif == options else { return }
                if let bytes {
                    self.estimates[options] = bytes
                    self.weightText = "≈ " + Format.bytes(UInt64(max(0, bytes)))
                } else {
                    self.weightText = "inconnu"
                }
            }
            estimate = task
            startedEstimates.append(task)
        }
    }

    private static func weight(of url: URL) -> String {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        return Format.bytes(UInt64(max(0, size)))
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
                               disabled: choice.disabledWidths)
                    .disabled(choice.format != .gif)
                    .opacity(choice.format == .gif ? 1 : 0.45)
            }
            GridRow {
                Text("Images par seconde").orbe(.texteS, Orbe.texte2)
                OrbeMenuPicker(selection: $choice.gif.frameStep,
                               options: AnimationExporter.gifFrameSteps.map {
                                   ($0, AnimationExportChoice.imagesPerSecondText($0))
                               },
                               disabled: choice.disabledSteps)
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
