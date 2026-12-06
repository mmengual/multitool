import AppKit
import AVFoundation
import ScreenCaptureKit

/// A finished recording, still in Captures/.recording/ until the store takes it.
struct RecordedMovie: Sendable {
    let url: URL            // finished file, in Captures/.recording/
    let pixelWidth: Int
    let pixelHeight: Int
    let scale: Double       // pixels per point of the recorded region
    let duration: Double    // seconds
}

/// What a movie file says about itself, read through the async AVFoundation API.
struct MovieInfo: Sendable {
    let pixelWidth: Int
    let pixelHeight: Int
    let duration: Double

    /// nil when the file isn't a readable movie with a video track.
    static func read(_ url: URL) async -> MovieInfo? {
        let asset = AVURLAsset(url: url)
        do {
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
            let size = try await track.load(.naturalSize)
            let duration = try await asset.load(.duration).seconds
            guard size.width >= 1, size.height >= 1, duration.isFinite, duration > 0 else { return nil }
            return MovieInfo(pixelWidth: Int(size.width.rounded()), pixelHeight: Int(size.height.rounded()),
                             duration: duration)
        } catch {
            return nil
        }
    }
}

/// Records a region of a display to an H.264 MP4: SCStream for the frames,
/// AVAssetWriter for the file (SCRecordingOutput needs macOS 15).
@MainActor
final class CaptureRecorder: NSObject, ObservableObject {
    static let shared = CaptureRecorder()
    enum State: Equatable { case idle, starting, recording(since: Date), finishing }
    @Published private(set) var state: State = .idle
    static let maximumDuration: TimeInterval = 600

    /// Called on the main actor when the recording must end without the user:
    /// maximum duration reached, sleep, or the stream stopped with an error. The owner calls `stop()`.
    var onInterrupted: (() -> Void)?

    private var stream: SCStream?
    private var writer: MovieWriter?
    private var destination: URL?
    private var scale: Double = 1
    private var frameWindow: RecordingFrameWindow?
    private var framePlace: (region: CGRect, screen: NSScreen)?
    /// Set by `cancelStart()` during `starting`: `start` sees it after each await.
    private var cancelRequested = false
    /// A stream or writer failure during `starting`: `start` fails with it.
    private var startFailure: String?
    /// The first frame may come before `startCapture` resumes: the frame waits for `.recording`.
    private var firstFrameArrived = false
    /// `onInterrupted` is called once per recording.
    private var interrupted = false
    private var stopping: Task<RecordedMovie?, Never>?
    private var limitTimer: Timer?
    private var sleepObserver: NSObjectProtocol?

    /// Beyond this, the image is scaled down to fit.
    private static let maximumPixels = CGSize(width: 3840, height: 2160)

    /// `region`: display-local top-left points. Writes to `destination`.
    /// `keeping`: Multitool windows left in the image (the `--record-demo` pattern).
    /// Throws `CaptureError`. Shows the frame around the region once frames arrive.
    func start(screen: NSScreen, region: CGRect, destination: URL, keeping: [CGWindowID] = []) async throws {
        guard state == .idle else { throw CaptureError.failed("a recording is already running") }
        state = .starting
        cancelRequested = false
        startFailure = nil
        firstFrameArrived = false
        interrupted = false
        self.destination = destination
        do {
            try await open(screen: screen, region: region, destination: destination, keeping: keeping)
        } catch {
            await tearDown()
            state = .idle
            throw error
        }
    }

    /// Ends the file. nil when nothing was recorded (the file is removed).
    /// During `starting`, marks the cancellation and returns nil. A second call
    /// waits for the first and returns the same result.
    func stop() async -> RecordedMovie? {
        if let stopping { return await stopping.value }
        switch state {
        case .idle, .finishing:
            return nil
        case .starting:
            cancelStart()
            return nil
        case .recording:
            break
        }
        let task = Task { await self.finish() }
        stopping = task
        let movie = await task.value
        stopping = nil
        return movie
    }

    /// During `starting`, at once: a resumption of `start` already queued on
    /// the main actor sees it, and `start` throws `CaptureError.cancelled`
    /// after removing its file. No effect in other states.
    func cancelStart() {
        if state == .starting { cancelRequested = true }
    }

    // MARK: Start

    private func open(screen: NSScreen, region: CGRect, destination: URL, keeping: [CGWindowID]) async throws {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else { throw CaptureError.noDisplay }
        let displayID = CGDirectDisplayID(number.uint32Value)
        guard let geometry = Self.geometry(region: region, screen: screen)
        else { throw CaptureError.failed("region outside the display") }
        scale = Double(geometry.width) / geometry.sourceRect.width
        // Around the final rect: the odd pixel dropped for H.264 is outside it.
        framePlace = (geometry.sourceRect, screen)

        // Off-screen windows too, like CaptureEngine: a window ordered out stays excluded.
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            throw CaptureError.failed(error.localizedDescription)
        }
        try checkCancel()
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw CaptureError.noDisplay
        }
        let pid = getpid()
        let kept = content.windows.filter { keeping.contains($0.windowID) }
        let filter: SCContentFilter
        if let app = content.applications.first(where: { $0.processID == pid }) {
            // The whole app: windows opened later (the frame, the gallery, the popover) stay out too.
            filter = SCContentFilter(display: display, excludingApplications: [app], exceptingWindows: kept)
        } else {
            Log.screenshot.info("recording: Multitool not listed, its windows are excluded one by one")
            let ours = content.windows.filter {
                $0.owningApplication?.processID == pid && !keeping.contains($0.windowID)
            }
            filter = SCContentFilter(display: display, excludingWindows: ours)
        }

        let configuration = SCStreamConfiguration()
        configuration.sourceRect = geometry.sourceRect
        configuration.width = geometry.width
        configuration.height = geometry.height
        configuration.scalesToFit = geometry.scalesToFit
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.showsCursor = true
        configuration.queueDepth = 6
        configuration.captureResolution = .best

        let writer = try MovieWriter(url: destination, width: geometry.width, height: geometry.height,
            onFirstFrame: { [weak self] in
                Task { @MainActor in
                    self?.firstFrameArrived = true
                    self?.showFrame()
                }
            },
            onFailure: { [weak self] message in
                Task { @MainActor in self?.fail("file writing failed: \(message)") }
            })
        self.writer = writer
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        do {
            try stream.addStreamOutput(writer, type: .screen, sampleHandlerQueue: writer.queue)
        } catch {
            throw CaptureError.failed(error.localizedDescription)
        }
        self.stream = stream
        do {
            try await stream.startCapture()
        } catch {
            self.stream = nil
            throw CaptureError.failed(error.localizedDescription)
        }
        try checkCancel()

        let since = Date()
        state = .recording(since: since)
        if firstFrameArrived { showFrame() }
        let limit = Timer(timeInterval: Self.maximumDuration, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.interrupt("maximum duration reached") }
        }
        // Common modes: the limit holds while a menu is open.
        RunLoop.main.add(limit, forMode: .common)
        limitTimer = limit
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // Synchronously: the stop must start before the Mac sleeps.
            MainActor.assumeIsolated { self?.interrupt("the Mac goes to sleep") }
        }
        Log.screenshot.info("recording started: \(geometry.width)×\(geometry.height) px")
    }

    private func checkCancel() throws {
        if cancelRequested { throw CaptureError.cancelled }
        if let startFailure { throw CaptureError.failed(startFailure) }
    }

    /// After a failed or cancelled start: no stream survives without its owner.
    private func tearDown() async {
        endWatchers()
        if let stream {
            // A stream already stopped throws: nothing to do then.
            try? await stream.stopCapture()
        }
        stream = nil
        await writer?.cancel()
        writer = nil
        if let destination { try? FileManager.default.removeItem(at: destination) }
        destination = nil
    }

    // MARK: Stop

    private func finish() async -> RecordedMovie? {
        state = .finishing
        // Taken first, on the host clock like the frames: the last image lasts until the stop.
        // Frames delivered while the stream stops come after it: the writer keeps them.
        let end = CMClockGetTime(CMClockGetHostTimeClock())
        endWatchers()
        if let stream { try? await stream.stopCapture() }
        let written = await writer?.finish(at: end) ?? false
        stream = nil
        writer = nil
        let url = destination
        destination = nil
        defer { state = .idle }
        guard let url else { return nil }
        guard written, let info = await MovieInfo.read(url) else {
            Log.screenshot.error("recording: nothing usable written, file removed")
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        Log.screenshot.info("recording ended: \(info.pixelWidth)×\(info.pixelHeight) px, \(info.duration) s")
        return RecordedMovie(url: url, pixelWidth: info.pixelWidth, pixelHeight: info.pixelHeight,
                             scale: scale, duration: info.duration)
    }

    /// A stream or writer failure: during `starting`, `start` fails at its next
    /// check, and `tearDown` cleans up. Later, the owner stops the recording.
    private func fail(_ reason: String) {
        if state == .starting {
            if startFailure == nil { startFailure = reason }
        } else {
            interrupt(reason)
        }
    }

    private func interrupt(_ reason: String) {
        guard case .recording = state, !interrupted else { return }
        interrupted = true
        Log.screenshot.info("recording interrupted: \(reason, privacy: .public)")
        onInterrupted?()
    }

    private func endWatchers() {
        limitTimer?.invalidate()
        limitTimer = nil
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        sleepObserver = nil
        frameWindow?.orderOut(nil)
        frameWindow = nil
        framePlace = nil
    }

    private func showFrame() {
        guard case .recording = state, frameWindow == nil, let place = framePlace else { return }
        let window = RecordingFrameWindow(region: place.region, screen: place.screen)
        window.orderFrontRegardless()
        frameWindow = window
    }

    // MARK: Geometry

    private struct Geometry {
        let sourceRect: CGRect      // display-local top-left points
        let width: Int              // output pixels
        let height: Int
        let scalesToFit: Bool
    }

    /// Snaps the region outward to whole pixels, then drops the odd pixel of
    /// each side: H.264 wants even sizes, and the source loses that pixel too,
    /// so ScreenCaptureKit doesn't resample. Over 3840 × 2160, scaled down to fit.
    private static func geometry(region: CGRect, screen: NSScreen) -> Geometry? {
        let scale = screen.backingScaleFactor
        let bounds = CGRect(origin: .zero, size: screen.frame.size)
        let aligned = pixelAligned(region, scale: scale).intersection(bounds)
        guard !aligned.isNull else { return nil }
        let pixelWidth = Int((aligned.width * scale).rounded()) & ~1
        let pixelHeight = Int((aligned.height * scale).rounded()) & ~1
        guard pixelWidth >= 2, pixelHeight >= 2 else { return nil }
        let source = CGRect(x: aligned.minX, y: aligned.minY,
                            width: CGFloat(pixelWidth) / scale, height: CGFloat(pixelHeight) / scale)
        let fit = min(1, maximumPixels.width / CGFloat(pixelWidth), maximumPixels.height / CGFloat(pixelHeight))
        guard fit < 1 else {
            return Geometry(sourceRect: source, width: pixelWidth, height: pixelHeight, scalesToFit: false)
        }
        let width = max(2, Int(CGFloat(pixelWidth) * fit) & ~1)
        let height = max(2, Int(CGFloat(pixelHeight) * fit) & ~1)
        return Geometry(sourceRect: source, width: width, height: height, scalesToFit: true)
    }

    /// Same rule as CaptureEngine: outward to whole pixels.
    private static func pixelAligned(_ rect: CGRect, scale: CGFloat) -> CGRect {
        let minX = (rect.minX * scale).rounded(.down) / scale
        let minY = (rect.minY * scale).rounded(.down) / scale
        let maxX = (rect.maxX * scale).rounded(.up) / scale
        let maxY = (rect.maxY * scale).rounded(.up) / scale
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

extension CaptureRecorder: SCStreamDelegate {
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        let message = error.localizedDescription
        Task { @MainActor in self.fail("stream stopped: \(message)") }
    }
}

// MARK: - Writer

/// Receives the frames and writes the MP4. Every mutable property is only
/// touched on `queue`, the stream's sample handler queue, which also ends the file.
private final class MovieWriter: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "Multitool.CaptureRecorder.writer", qos: .userInitiated)
    private let url: URL
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let onFirstFrame: @Sendable () -> Void
    private let onFailure: @Sendable (String) -> Void

    private var sessionStarted = false
    private var framesWritten = 0
    private var lastBuffer: CMSampleBuffer?
    private var firstTime = CMTime.invalid
    private var lastTime = CMTime.invalid
    private var finished = false
    private var failureReported = false

    init(url: URL, width: Int, height: Int,
         onFirstFrame: @escaping @Sendable () -> Void,
         onFailure: @escaping @Sendable (String) -> Void) throws {
        self.url = url
        self.onFirstFrame = onFirstFrame
        self.onFailure = onFailure
        do {
            writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        } catch {
            throw CaptureError.failed(error.localizedDescription)
        }
        // 600 MB at most for 10 minutes: under the gallery's 2 GB default.
        let bitRate = min(max(width * height * 2, 2_000_000), 8_000_000)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitRate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalDurationKey: 2,
                AVVideoExpectedSourceFrameRateKey: 30,
            ] as [String: Any],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        writer.shouldOptimizeForNetworkUse = true
        guard writer.canAdd(input) else { throw CaptureError.failed("video input refused") }
        writer.add(input)
        super.init()
        // Before the stream starts: nothing else touches the writer yet.
        guard writer.startWriting() else {
            throw CaptureError.failed(writer.error?.localizedDescription ?? "writer did not start")
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .screen, !finished, sampleBuffer.isValid,
              CMSampleBufferGetImageBuffer(sampleBuffer) != nil, Self.carriesFrame(sampleBuffer) else { return }
        let time = sampleBuffer.presentationTimeStamp
        guard time.isValid, !lastTime.isValid || time > lastTime else { return }
        guard writer.status == .writing else { reportFailure(); return }
        if !sessionStarted {
            writer.startSession(atSourceTime: time)
            sessionStarted = true
            firstTime = time
        }
        // A frame the encoder can't take now is skipped: the next one follows soon.
        guard input.isReadyForMoreMediaData else { return }
        guard input.append(sampleBuffer) else { reportFailure(); return }
        framesWritten += 1
        lastBuffer = sampleBuffer
        lastTime = time
        if framesWritten == 1 { onFirstFrame() }
    }

    /// The first frame of a stream may come as `.started`. `.idle` frames carry no new image.
    private static func carriesFrame(_ buffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return false }
        return status == .complete || status == .started
    }

    private func reportFailure() {
        guard !failureReported else { return }
        failureReported = true
        onFailure(writer.error?.localizedDescription ?? "status \(writer.status.rawValue)")
    }

    /// After the stream stopped. `end` is on the host clock, like the frames.
    /// true when the file is complete and holds at least one frame.
    func finish(at end: CMTime) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { self.finishOnQueue(at: end) { continuation.resume(returning: $0) } }
        }
    }

    private func finishOnQueue(at end: CMTime, done: @escaping (Bool) -> Void) {
        finished = true
        guard framesWritten > 0, writer.status == .writing else {
            if writer.status == .writing { writer.cancelWriting() }
            done(false)
            return
        }
        Log.screenshot.info("""
            recording: \(self.framesWritten) frame(s), first at \(self.firstTime.seconds) s, \
            last at \(self.lastTime.seconds) s, stop at \(end.seconds) s (host clock)
            """)
        var endTime = end
        if let last = lastBuffer, end > lastTime {
            // The stream sends nothing while the region doesn't change: the last
            // frame is written again at the stop, or the file would end with it.
            if let copy = Self.copy(last, at: end) {
                var waits = 0
                while !input.isReadyForMoreMediaData && waits < 50 {
                    Thread.sleep(forTimeInterval: 0.01)
                    waits += 1
                }
                if !input.isReadyForMoreMediaData || !input.append(copy) {
                    Log.screenshot.error("recording: last frame not extended to the stop")
                }
            }
        } else {
            // Frames delivered while the stream stopped: the file ends one frame
            // after the last. More than 1 s ahead, they are not on the host clock.
            if (lastTime - end).seconds > 1 {
                Log.screenshot.error("recording: frame timestamps not on the host clock")
            }
            endTime = lastTime + CMTime(value: 1, timescale: 30)
        }
        lastBuffer = nil
        input.markAsFinished()
        writer.endSession(atSourceTime: endTime)
        writer.finishWriting { [writer] in done(writer.status == .completed) }
    }

    private static func copy(_ buffer: CMSampleBuffer, at time: CMTime) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var copy: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: buffer,
                                                           sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                                           sampleBufferOut: &copy)
        return status == noErr ? copy : nil
    }

    /// A start that didn't go through: the file is dropped.
    func cancel() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                self.finished = true
                self.lastBuffer = nil
                if self.writer.status == .writing { self.writer.cancelWriting() }
                continuation.resume()
            }
        }
    }
}

// MARK: - Frame

/// A red line just outside the recorded region. Out of the image: the stream
/// excludes every Multitool window. Where the region touches the screen edge,
/// the line is off screen.
final class RecordingFrameWindow: NSWindow {
    private static let lineWidth: CGFloat = 2

    /// `region`: display-local top-left points of `screen`.
    init(region: CGRect, screen: NSScreen) {
        let global = CGRect(x: screen.frame.minX + region.minX,
                            y: screen.frame.maxY - region.maxY,
                            width: region.width, height: region.height)
        let frame = global.insetBy(dx: -Self.lineWidth, dy: -Self.lineWidth)
        super.init(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        contentView = FrameView(frame: NSRect(origin: .zero, size: frame.size))
    }

    private final class FrameView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            let width = RecordingFrameWindow.lineWidth
            NSColor.systemRed.setStroke()
            let path = NSBezierPath(rect: bounds.insetBy(dx: width / 2, dy: width / 2))
            path.lineWidth = width
            path.stroke()
        }
    }
}
