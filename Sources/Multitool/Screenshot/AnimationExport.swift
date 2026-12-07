import AVFoundation
import ImageIO
import os
import UniformTypeIdentifiers

/// The file an animation is exported to, chosen in the save panel.
enum AnimationFormat: String, CaseIterable { case mp4, gif }

extension AnimationFormat {
    var contentType: UTType { self == .mp4 ? .mpeg4Movie : .gif }
    var fileExtension: String { rawValue }
}

struct GIFOptions: Hashable, Sendable {
    /// Fraction of the capture's width in points: 1, 0.66 or 0.5.
    var widthFraction: Double = 1
    var frameStep: Double = 0.08          // one of gifFrameSteps
}

/// Turns a recorded movie into what leaves the gallery.
enum AnimationExporter {
    static let gifFrameSteps = [0.04, 0.08, 0.10, 0.20]     // 25, 12.5, 10, 5 images per second
    static let gifMaximumDuration = 60.0        // seconds
    static let gifWidthFractions = [1.0, 0.66, 0.5]
    /// Width × height × images at most. The encoder of macOS keeps the whole GIF
    /// in memory until it writes it, about 11 bytes per pixel: some 1 GB at the peak.
    static let gifPixelBudget = 90_000_000
    /// The estimate's sample: 144 images at most, 48 in memory at once.
    private static let estimateRuns = 3
    private static let estimateRunLength = 48

    /// The capture's size in points times the fraction, rounded to the pixel.
    static func gifPixelSize(pixelWidth: Int, pixelHeight: Int, scale: Double, options: GIFOptions) -> CGSize {
        let points = scale > 0 ? scale : 1
        let width = (Double(pixelWidth) / points * options.widthFraction).rounded()
        let height = (Double(pixelHeight) / points * options.widthFraction).rounded()
        return CGSize(width: max(1, width), height: max(1, height))
    }

    /// One GIF image for each `k × frameStep` below the edited duration.
    static func gifFrameCount(duration: Double, frameStep: Double) -> Int {
        // The small margin keeps an exact multiple from counting one image more.
        max(1, Int((duration / frameStep - 1e-6).rounded(.up)))
    }

    /// true up to `gifMaximumDuration`, with half a second more: a recording
    /// stopped at 60 s lasts a few hundredths longer, and shows as "1:00".
    static func gifDurationAllowed(_ duration: Double) -> Bool {
        duration.isFinite && duration < gifMaximumDuration + 0.5
    }

    /// true when the GIF of this animation at this width and step stays within `gifPixelBudget`.
    /// `duration`: the edited one, montage applied.
    static func gifFitsBudget(pixelWidth: Int, pixelHeight: Int, scale: Double, duration: Double,
                              options: GIFOptions) -> Bool {
        let size = gifPixelSize(pixelWidth: pixelWidth, pixelHeight: pixelHeight, scale: scale, options: options)
        return Double(size.width) * Double(size.height)
            * Double(gifFrameCount(duration: duration, frameStep: options.frameStep)) <= Double(gifPixelBudget)
    }

    /// Encodes 3 runs of 48 consecutive GIF images spread over the movie, or the
    /// whole GIF when it has no more images than that. The encoder of macOS writes
    /// only what changed since the previous image, and gets cheaper over the first
    /// few dozen images: shorter runs overestimate (+26 % with 8 runs of 4 on the
    /// 60 s demo, +6 % with these). The estimate is the weight of a first image plus
    /// the mean weight of a following one for each other image.
    static func estimateGIFBytes(movie: URL, montage: AnimationMontage, scale: Double,
                                 options: GIFOptions) async throws -> Int64 {
        let source = try await MovieSource.load(movie)
        let timeline = montage.timeline(duration: source.duration)
        let size = gifPixelSize(pixelWidth: source.pixelWidth, pixelHeight: source.pixelHeight,
                                scale: scale, options: options)
        let count = gifFrameCount(duration: timeline.duration, frameStep: options.frameStep)
        let runs = count > estimateRuns * estimateRunLength ? estimateRuns : 1
        let length = runs > 1 ? estimateRunLength : count
        var first = 0.0, following = 0.0
        for i in 0..<runs {
            try Task.checkCancellation()
            // The first and the last run included.
            let k = runs > 1 ? i * (count - length) / (runs - 1) : 0
            var images: [CGImage] = []
            try gifImages(source, timeline: timeline, step: options.frameStep, size: size,
                          range: k..<(k + length)) { images.append($0) }
            let one = try encodedSize(Array(images.prefix(1)), step: options.frameStep)
            first += Double(one)
            if images.count > 1 {
                following += Double(max(0, try encodedSize(images, step: options.frameStep) - one))
                    / Double(images.count - 1)
            }
        }
        let estimate = first / Double(runs) + Double(count - 1) * following / Double(runs)
        return Int64(estimate.rounded())
    }

    /// Writes to a temporary file in a folder of the destination's volume, then
    /// moves it to `destination`. Removes it when cancelled. Throws beyond
    /// `gifMaximumDuration` or `gifPixelBudget`, both on the edited animation.
    static func writeGIF(movie: URL, montage: AnimationMontage, scale: Double, options: GIFOptions,
                         to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let source = try await MovieSource.load(movie)
        let timeline = montage.timeline(duration: source.duration)
        let size = gifPixelSize(pixelWidth: source.pixelWidth, pixelHeight: source.pixelHeight,
                                scale: scale, options: options)
        let count = gifFrameCount(duration: timeline.duration, frameStep: options.frameStep)
        guard gifDurationAllowed(timeline.duration) else {
            throw CaptureError.failed("GIF over the maximum duration: \(timeline.duration) s")
        }
        guard Double(size.width) * Double(size.height) * Double(count) <= Double(gifPixelBudget) else {
            throw CaptureError.failed("GIF over the pixel budget: \(Int(size.width))×\(Int(size.height)) px, \(count) images")
        }
        let folder = try temporaryFolder(for: destination)
        defer { removeTemporaryFolder(folder) }
        let temporary = folder.appendingPathComponent(destination.lastPathComponent)

        guard let gif = CGImageDestinationCreateWithURL(temporary as CFURL, UTType.gif.identifier as CFString,
                                                        count, nil)
        else { throw CaptureError.failed("GIF encoder unavailable") }
        CGImageDestinationSetProperties(gif, gifFileProperties)
        var written = 0
        var reported = -1
        let frameProperties = gifFrameProperties(step: options.frameStep)
        try gifImages(source, timeline: timeline, step: options.frameStep, size: size, range: 0..<count) { image in
            CGImageDestinationAddImage(gif, image, frameProperties)
            written += 1
            let percent = written * 100 / count
            if percent != reported {
                reported = percent
                progress(Double(written) / Double(count))
            }
        }
        try Task.checkCancellation()
        guard CGImageDestinationFinalize(gif) else { throw CaptureError.failed("GIF encoding failed") }
        try Task.checkCancellation()
        try place(temporary, at: destination)
    }

    /// The MP4 export: a copy of the recorded file, through a temporary file too.
    static func copyMovie(_ movie: URL, to destination: URL) throws {
        let folder = try temporaryFolder(for: destination)
        defer { removeTemporaryFolder(folder) }
        let temporary = folder.appendingPathComponent(destination.lastPathComponent)
        try FileManager.default.copyItem(at: movie, to: temporary)
        try place(temporary, at: destination)
    }

    /// Renders the edited movie: H.264, no sound, 30 images per second at most.
    /// Writes `destination` itself, replacing it: the caller gives a temporary path.
    /// Cancelling the task cancels the export session.
    static func writeMovie(movie: URL, montage: AnimationMontage, to destination: URL,
                           progress: @escaping @Sendable (Double) -> Void) async throws {
        let asset = AVURLAsset(url: movie)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw CaptureError.failed("unreadable movie") }
        let composition = try await montage.timeline(duration: duration).composition(of: asset)
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality)
        else { throw CaptureError.failed("movie export unavailable") }
        if montage.speed > 1 {
            // Faster than recorded: the frames come closer than 1/30 s, kept at 30 per second.
            let video = try await AVMutableVideoComposition.videoComposition(withPropertiesOf: composition)
            video.frameDuration = CMTime(value: 1, timescale: 30)
            session.videoComposition = video
        }
        try? FileManager.default.removeItem(at: destination)
        session.outputURL = destination
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true
        let box = ExportSessionBox(session)
        try await withTaskCancellationHandler {
            // Cancelled while the movie loaded: no encoding starts.
            try Task.checkCancellation()
            // macOS 14: no async export, its progress is read at intervals.
            let watcher = Task {
                while !Task.isCancelled {
                    progress(Double(box.session.progress))
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
            }
            defer { watcher.cancel() }
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                box.session.exportAsynchronously { done.resume() }
            }
        } onCancel: {
            box.session.cancelExport()
        }
        switch session.status {
        case .completed:
            progress(1)
        case .cancelled:
            try? FileManager.default.removeItem(at: destination)
            throw CancellationError()
        default:
            try? FileManager.default.removeItem(at: destination)
            throw CaptureError.failed("movie export: \(session.error?.localizedDescription ?? "unknown")")
        }
    }

    /// The export session, handed to the cancel handler and the progress watcher.
    private final class ExportSessionBox: @unchecked Sendable {
        let session: AVAssetExportSession
        init(_ session: AVAssetExportSession) { self.session = session }
    }

    /// On quit: an export still running can't clean up after itself.
    static func removeTemporaryFiles() {
        let folders = temporaryFolders.withLock { $0 }
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
    }

    /// A PNG of the movie at `time`, else at `min(1 s, duration / 2)`, `maxPixels` at most on its longer side.
    static func thumbnail(movie: URL, maxPixels: Int, at time: Double? = nil) async throws -> Data {
        let asset = AVURLAsset(url: movie)
        let duration = try await asset.load(.duration).seconds
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixels, height: maxPixels)
        // The exact time: the default tolerance falls back to the first key frame.
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let wanted = time ?? min(1, duration / 2)
        let seconds = duration.isFinite ? max(0, min(wanted, duration)) : 0
        let image = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw CaptureError.failed("PNG encoder unavailable") }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CaptureError.failed("PNG encoding failed") }
        return data as Data
    }

    // MARK: Private

    private struct MovieSource {
        let asset: AVURLAsset
        let track: AVAssetTrack
        let pixelWidth: Int
        let pixelHeight: Int
        let duration: Double

        static func load(_ url: URL) async throws -> MovieSource {
            let asset = AVURLAsset(url: url)
            guard let track = try await asset.loadTracks(withMediaType: .video).first
            else { throw CaptureError.failed("no video track") }
            let size = try await track.load(.naturalSize)
            let duration = try await asset.load(.duration).seconds
            guard size.width >= 1, size.height >= 1, duration.isFinite, duration > 0
            else { throw CaptureError.failed("unreadable movie") }
            return MovieSource(asset: asset, track: track, pixelWidth: Int(size.width.rounded()),
                               pixelHeight: Int(size.height.rounded()), duration: duration)
        }
    }

    /// Loops forever.
    private static let gifFileProperties = [
        kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0],
    ] as CFDictionary

    /// The unclamped delay too: the plain one alone is read as 0.1 s at least.
    /// The 4 steps are whole hundredths: the GIF keeps the animation's speed.
    private static func gifFrameProperties(step: Double) -> CFDictionary {
        [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: step,
                kCGImagePropertyGIFUnclampedDelayTime: step,
            ],
        ] as CFDictionary
    }

    /// The GIF images of `range`, in order, at the GIF's size: image k shows the
    /// newest frame of the movie whose edited time is at or before k × step. A frame
    /// in a cut replaces the one before it at the start of the next kept range.
    /// One pass of the reader, where the generator would decode again from the key
    /// frame for each image. Stops at the next image when the task is cancelled.
    private static func gifImages(_ source: MovieSource, timeline: MontageTimeline, step: Double, size: CGSize,
                                  range: Range<Int>, _ body: (CGImage) throws -> Void) throws {
        guard !range.isEmpty else { return }
        let reader = try AVAssetReader(asset: source.asset)
        if range.lowerBound > 0 {
            // An estimate's sample. Without the frame on screen at the start of the
            // range, the first one read stands in for it.
            reader.timeRange = CMTimeRange(
                start: CMTime(seconds: timeline.movieTime(ofEditedTime: Double(range.lowerBound) * step),
                              preferredTimescale: 600),
                end: CMTime(seconds: timeline.movieTime(ofEditedTime: Double(range.upperBound) * step),
                            preferredTimescale: 600))
        }
        let output = AVAssetReaderTrackOutput(track: source.track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw CaptureError.failed("movie reader refused the track") }
        reader.add(output)
        guard reader.startReading() else {
            throw CaptureError.failed("movie reader: \(reader.error?.localizedDescription ?? "unknown")")
        }
        defer { if reader.status == .reading { reader.cancelReading() } }

        // The newest frame is scaled once, when first shown, then repeated while
        // the screen stays still.
        var index = range.lowerBound
        var newest: CVPixelBuffer?
        var newestImage: CGImage?
        func emit() throws {
            try Task.checkCancellation()
            if newestImage == nil, let buffer = newest {
                newestImage = scaled(buffer, to: size)
                newest = nil
            }
            guard let image = newestImage else { throw CaptureError.failed("GIF frame failed") }
            try body(image)
            index += 1
        }

        while index < range.upperBound {
            let more: Bool = try autoreleasepool {
                guard let sample = output.copyNextSampleBuffer() else { return false }
                guard let buffer = CMSampleBufferGetImageBuffer(sample) else { return true }
                // After the last kept range: nothing more is shown.
                guard let time = timeline.editedTime(ofMovieTime: CMSampleBufferGetPresentationTimeStamp(sample).seconds)
                else { return false }
                // The first frame also stands for the images before it.
                while index < range.upperBound, Double(index) * step < time,
                      newest != nil || newestImage != nil {
                    try emit()
                }
                newest = buffer
                newestImage = nil
                return true
            }
            if !more { break }
        }
        if reader.status == .failed {
            throw CaptureError.failed("movie reader: \(reader.error?.localizedDescription ?? "unknown")")
        }
        // The last frame lasts until the end of the edited animation.
        while index < range.upperBound { try autoreleasepool { try emit() } }
    }

    /// The weight of these images as a GIF, in memory.
    private static func encodedSize(_ images: [CGImage], step: Double) throws -> Int {
        let data = NSMutableData()
        guard let gif = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, images.count, nil)
        else { throw CaptureError.failed("GIF encoder unavailable") }
        CGImageDestinationSetProperties(gif, gifFileProperties)
        let properties = gifFrameProperties(step: step)
        for image in images { CGImageDestinationAddImage(gif, image, properties) }
        guard CGImageDestinationFinalize(gif) else { throw CaptureError.failed("GIF encoding failed") }
        return data.length
    }

    /// Temporary folders of the exports running, removed on quit.
    private static let temporaryFolders = OSAllocatedUnfairLock(initialState: Set<URL>())

    /// On the destination's volume, never in the user's folder.
    private static func temporaryFolder(for destination: URL) throws -> URL {
        let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                 appropriateFor: destination, create: true)
        temporaryFolders.withLock { _ = $0.insert(folder) }
        return folder
    }

    private static func removeTemporaryFolder(_ folder: URL) {
        try? FileManager.default.removeItem(at: folder)
        temporaryFolders.withLock { _ = $0.remove(folder) }
    }

    /// The save panel already asked before replacing an existing file.
    private static func place(_ temporary: URL, at destination: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try fm.moveItem(at: temporary, to: destination)
        }
    }

    /// The BGRA frame of the reader, drawn at the GIF's size.
    private static func scaled(_ buffer: CVPixelBuffer, to size: CGSize) -> CGImage? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: base, width: CVPixelBufferGetWidth(buffer),
                                      height: CVPixelBufferGetHeight(buffer), bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue),
              let image = context.makeImage()
        else { return nil }
        // Drawn while the buffer is still locked.
        return scaled(image, to: size)
    }

    private static func scaled(_ image: CGImage, to size: CGSize) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(origin: .zero, size: size))
        return context.makeImage()
    }
}
