import AVFoundation

/// The montage of one animation, as stored in montage.json. Times in seconds of the recorded movie.
struct AnimationMontage: Codable, Equatable, Sendable {
    struct Cut: Codable, Equatable, Sendable { var from: Double; var to: Double }
    var version = 1
    var start: Double = 0          // trimmed beginning
    var end: Double? = nil         // trimmed end, nil: the movie's end
    var cuts: [Cut] = []           // removed passages, inside start...end
    var speed: Double = 1          // one of `speeds`

    static let speeds = [0.5, 1, 1.5, 2, 4]
    static let minimumKept = 0.2   // seconds of movie kept at least
    static let minimumCut = 0.1    // a shorter cut is dropped
    /// Below this, a trim at either end is no trim: the recorded movie's own rounding.
    private static let tolerance = 0.001

    init() {}

    /// Keys missing from a file written by a later version take their default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        start = try c.decodeIfPresent(Double.self, forKey: .start) ?? 0
        end = try c.decodeIfPresent(Double.self, forKey: .end)
        cuts = try c.decodeIfPresent([Cut].self, forKey: .cuts) ?? []
        speed = try c.decodeIfPresent(Double.self, forKey: .speed) ?? 1
    }

    /// Nothing changed: the animation is its recorded movie.
    var isEmpty: Bool { start <= 0 && end == nil && cuts.isEmpty && speed == 1 }

    /// Clamped to 0...duration, cuts sorted, merged, clipped to start...end, short ones dropped,
    /// a cut touching start or end folded into it, speed snapped to `speeds`.
    /// A montage that would keep less than `minimumKept` is returned unchanged from `self`'s
    /// previous valid form by the caller: `normalized` returns nil in that case.
    func normalized(duration: Double) -> AnimationMontage? {
        guard duration.isFinite, duration > 0 else { return nil }
        func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double {
            value.isFinite ? min(max(value, low), high) : low
        }
        var low = clamp(start, 0, duration)
        var high = clamp(end ?? duration, 0, duration)
        guard high > low else { return nil }

        // Clipped to start...end, in order, then merged where they overlap or touch.
        var merged: [Cut] = []
        let clipped = cuts
            .map { Cut(from: clamp(min($0.from, $0.to), low, high), to: clamp(max($0.from, $0.to), low, high)) }
            .filter { $0.to > $0.from }
            .sorted { $0.from < $1.from }
        for cut in clipped {
            if let last = merged.last, cut.from <= last.to {
                merged[merged.count - 1].to = max(last.to, cut.to)
            } else {
                merged.append(cut)
            }
        }
        // A cut at either end moves that end: merged cuts never touch each other.
        if let first = merged.first, first.from <= low { low = first.to; merged.removeFirst() }
        if let last = merged.last, last.to >= high { high = last.from; merged.removeLast() }
        merged.removeAll { $0.to - $0.from < Self.minimumCut }

        let kept = (high - low) - merged.reduce(0) { $0 + ($1.to - $1.from) }
        guard kept >= Self.minimumKept else { return nil }

        var result = AnimationMontage()
        result.version = version
        result.start = low < Self.tolerance ? 0 : low
        result.end = high > duration - Self.tolerance ? nil : high
        result.cuts = merged
        result.speed = speed.isFinite ? Self.speeds.min { abs($0 - speed) < abs($1 - speed) } ?? 1 : 1
        return result
    }

    /// The kept ranges of the normalized montage. An invalid montage keeps the whole movie.
    func timeline(duration: Double) -> MontageTimeline {
        let length = duration.isFinite ? max(0, duration) : 0
        let montage = normalized(duration: length) ?? AnimationMontage()
        var kept: [ClosedRange<Double>] = []
        var from = montage.start
        for cut in montage.cuts {
            kept.append(from...cut.from)
            from = cut.to
        }
        kept.append(from...(montage.end ?? length))
        return MontageTimeline(kept: kept, speed: montage.speed)
    }
}

/// The pure mapping between the recorded movie's time and the edited animation's time.
struct MontageTimeline: Equatable, Sendable {
    let kept: [ClosedRange<Double>]      // movie time, sorted, never empty
    let speed: Double

    /// Seconds of the edited animation: kept seconds / speed.
    var duration: Double {
        kept.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) } / speed
    }

    /// The edited time at which the movie frame stamped `time` shows. A frame inside a cut
    /// or before the start maps to the edited time of the next kept range's start: it is
    /// the frame on screen there until a newer one comes. nil after the last kept range.
    func editedTime(ofMovieTime time: Double) -> Double? {
        var offset = 0.0
        for range in kept {
            if time < range.lowerBound { return offset / speed }
            if time <= range.upperBound { return (offset + time - range.lowerBound) / speed }
            offset += range.upperBound - range.lowerBound
        }
        return nil
    }

    /// The movie time shown at this edited time, clamped to the animation.
    /// At the joint of 2 kept ranges, the later one's start: it is what plays from there.
    func movieTime(ofEditedTime time: Double) -> Double {
        var remaining = min(max(time.isFinite ? time : 0, 0), duration) * speed
        for range in kept {
            let length = range.upperBound - range.lowerBound
            if remaining < length { return range.lowerBound + remaining }
            remaining -= length
        }
        return kept.last?.upperBound ?? 0
    }

    /// The kept ranges as an AVFoundation composition: one video track, speed applied.
    func composition(of asset: AVAsset) async throws -> AVMutableComposition {
        guard let source = try await asset.loadTracks(withMediaType: .video).first
        else { throw CaptureError.failed("no video track") }
        let trackRange = try await source.load(.timeRange)
        let transform = try await source.load(.preferredTransform)
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .video,
                                                      preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw CaptureError.failed("composition track unavailable") }
        track.preferredTransform = transform
        var cursor = CMTime.zero
        for range in kept {
            // Bounded by the track: the movie's duration can run past its last frame.
            let start = CMTimeMaximum(CMTime(seconds: range.lowerBound, preferredTimescale: 600), trackRange.start)
            let end = CMTimeMinimum(CMTime(seconds: range.upperBound, preferredTimescale: 600), trackRange.end)
            guard end > start else { continue }
            let piece = CMTimeRange(start: start, end: end)
            try track.insertTimeRange(piece, of: source, at: cursor)
            cursor = cursor + piece.duration
        }
        guard cursor > .zero else { throw CaptureError.failed("montage keeps nothing of the track") }
        if speed != 1 {
            composition.scaleTimeRange(CMTimeRange(start: .zero, duration: cursor),
                                       toDuration: CMTimeMultiplyByFloat64(cursor, multiplier: 1 / speed))
        }
        return composition
    }
}
