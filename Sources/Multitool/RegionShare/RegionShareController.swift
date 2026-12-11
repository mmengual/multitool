import AppKit
import ScreenCaptureKit
import CoreMedia
import Combine

@MainActor
final class RegionShareController: NSObject, ObservableObject {
    static let shared = RegionShareController()

    enum State: Equatable {
        case idle
        case selecting
        case starting
        case sharing
        case error(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var currentRegion: CGRect?
    /// The scene is at a screen edge, or behind the other windows.
    @Published private(set) var sceneParked = false

    /// The frames posted on the scene, on the main thread. The settings and popover
    /// previews subscribe while their view exists.
    let framePublisher = PassthroughSubject<CMSampleBuffer, Never>()

    private let selector = RegionSelector()
    private let scene = ShareWindowController()
    private var stream: SCStream?
    private var relay: FrameRelay?
    /// The screen the region was drawn on: the one captured, and the scene's home.
    private var screen: NSScreen?
    /// Bumped by each start and stop: a start resuming after a stop gives up.
    private var session = 0
    private var settingsObserver: AnyCancellable?
    /// False during `--share-demo`, whose rate and height limit stand in for the settings.
    private var followsSettings = true
    /// What the running stream was configured with.
    private var applied = (fps: 0, maxHeight: 0)
    /// Configuration updates run one after the other, the last one wins.
    private var reconfiguration: Task<Void, Never>?

    override init() {
        super.init()
        selector.onComplete = { [weak self] rect in
            Task { @MainActor in
                guard let self else { return }
                if let rect, let screen = self.screen {
                    self.followsSettings = true
                    let settings = Settings.shared
                    await self.startStreaming(region: rect, screen: screen, fps: settings.regionShareFPS,
                                              maxHeight: settings.regionShareMaxHeight)
                } else {
                    self.screen = nil
                    self.state = .idle
                }
            }
        }
        scene.onClose = { [weak self] in
            Task { @MainActor in await self?.stop() }
        }
        // @Published sends before the value is stored: the new values come with the event.
        let settings = Settings.shared
        settingsObserver = settings.$regionShareFPS.combineLatest(settings.$regionShareMaxHeight)
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] fps, maxHeight in
                MainActor.assumeIsolated { self?.scheduleReconfiguration(fps: fps, maxHeight: maxHeight) }
            }
    }

    var isActive: Bool {
        switch state {
        case .sharing, .starting: return true
        default: return false
        }
    }

    // MARK: - Public

    /// The selector opens on the screen under the pointer, the one then captured.
    func startSelection() {
        switch state {
        case .idle, .error: break
        default: return
        }
        let screen = CaptureEngine.targetScreen()
        self.screen = screen
        state = .selecting
        selector.show(on: screen)
    }

    func cancelSelection() {
        guard state == .selecting else { return }
        selector.hide()
        screen = nil
        state = .idle
    }

    func stop() async {
        if state == .selecting {
            selector.hide()
        }
        session += 1
        let stream = self.stream
        self.stream = nil
        relay = nil
        scene.close()
        screen = nil
        currentRegion = nil
        sceneParked = false
        state = .idle
        if let stream {
            try? await stream.stopCapture()
        }
    }

    func parkScene() {
        guard state == .sharing else { return }
        scene.park()
        sceneParked = true
    }

    func showScene() {
        guard state == .sharing else { return }
        scene.bringForward()
        sceneParked = false
    }

    // MARK: - Development

    /// `--share-demo`: the region without the selector, `keeping` left in the image.
    /// `fps` and `maxHeight` stand in for the settings, which stay untouched.
    func startDemo(region: CGRect, screen: NSScreen, fps: Int, maxHeight: Int, keeping: [CGWindowID]) async {
        guard state == .idle else { return }
        followsSettings = false
        await startStreaming(region: region, screen: screen, fps: fps, maxHeight: maxHeight, keeping: keeping)
    }

    /// `--share-demo`: frames received from the stream and posted on the scene.
    var demoCounts: (received: Int, posted: Int, imageSize: CGSize) {
        (relay?.received ?? 0, scene.posted, scene.lastImageSize)
    }

    var demoSettings: String {
        "\(applied.fps) images/s, height limit " + (applied.maxHeight > 0 ? "\(applied.maxHeight) px" : "none")
            + ", queue depth \(Self.queueDepth)"
    }

    /// `--share-demo`: a settings change, without writing the settings.
    func demoReconfigure(fps: Int, maxHeight: Int) async {
        await reconfigure(fps: fps, maxHeight: maxHeight)
    }

    /// `--share-demo`: the scene's window, for the window list check.
    var sceneWindowNumber: Int? { scene.window?.windowNumber }

    // MARK: - Streaming setup

    private static let queueDepth = 3

    private func startStreaming(region: CGRect, screen: NSScreen, fps: Int, maxHeight: Int,
                                keeping: [CGWindowID] = []) async {
        session += 1
        let session = self.session
        state = .starting
        currentRegion = region
        self.screen = screen

        do {
            guard let geometry = Self.geometry(region: region, screen: screen,
                                               maxHeight: maxHeight) else {
                throw Self.failure("La zone est hors de l'écran")
            }
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            else { throw Self.failure("Écran introuvable") }
            let displayID = CGDirectDisplayID(number.uint32Value)

            // Before the content is read: the window-by-window fallback of the filter must
            // know the scene. Before the capture starts too: a still region sends a single
            // frame, the scene must be there for it.
            scene.show(imagePixels: geometry.pixelSize, on: screen)
            sceneParked = false
            // Off-screen windows too: the scene, parked or behind, stays excluded.
            var content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard session == self.session else { return }
            let pid = getpid()
            if !content.applications.contains(where: { $0.processID == pid }),
               let scene = scene.window?.windowNumber,
               !content.windows.contains(where: { $0.windowID == CGWindowID(scene) }) {
                // ScreenCaptureKit lists a new window after a pass of the window server.
                try? await Task.sleep(nanoseconds: 500_000_000)
                content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard session == self.session else { return }
            }
            guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                throw Self.failure("Écran introuvable")
            }

            // A pass still queued when this share stops must not reach the next one's scene.
            let relay = FrameRelay { [weak self] buffer in
                guard let self, self.session == session else { return }
                self.post(buffer)
            }
            let stream = SCStream(filter: Self.filter(content: content, display: display, keeping: keeping),
                                  configuration: Self.configuration(geometry, fps: fps),
                                  delegate: self)
            try stream.addStreamOutput(relay, type: .screen, sampleHandlerQueue: relay.queue)
            self.stream = stream
            self.relay = relay
            try await stream.startCapture()
            guard session == self.session else {
                try? await stream.stopCapture()
                return
            }
            applied = (fps, maxHeight)
            state = .sharing
            Log.app.info("share started: display \(displayID), \(geometry.width)×\(geometry.height) px, \(fps) images/s")
            // A setting changed while the share was starting: `reconfigure` skipped it.
            let settings = Settings.shared
            if followsSettings, (settings.regionShareFPS, settings.regionShareMaxHeight) != (fps, maxHeight) {
                scheduleReconfiguration(fps: settings.regionShareFPS, maxHeight: settings.regionShareMaxHeight)
            }
        } catch {
            guard session == self.session else { return }
            stream = nil
            relay = nil
            scene.close()
            self.screen = nil
            currentRegion = nil
            state = .error(error.localizedDescription)
        }
    }

    /// Main thread: the scene, then the previews.
    private func post(_ buffer: CMSampleBuffer) {
        scene.display(buffer)
        framePublisher.send(buffer)
    }

    private func scheduleReconfiguration(fps: Int, maxHeight: Int) {
        let previous = reconfiguration
        reconfiguration = Task {
            await previous?.value
            await reconfigure(fps: fps, maxHeight: maxHeight)
        }
    }

    /// A setting changed during a share: the stream takes it, the scene takes the new size.
    private func reconfigure(fps: Int, maxHeight: Int) async {
        guard state == .sharing, let stream, let region = currentRegion, let screen,
              let geometry = Self.geometry(region: region, screen: screen, maxHeight: maxHeight)
        else { return }
        do {
            try await stream.updateConfiguration(Self.configuration(geometry, fps: fps))
        } catch {
            Log.app.error("share: configuration update failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        guard stream === self.stream else { return }
        applied = (fps, maxHeight)
        scene.resize(imagePixels: geometry.pixelSize, parked: sceneParked)
        Log.app.info("share reconfigured: \(geometry.width)×\(geometry.height) px, \(fps) images/s")
    }

    // MARK: - Geometry and configuration

    struct Geometry {
        /// Display-local top-left points, snapped outward to whole pixels.
        var sourceRect: CGRect
        var width: Int
        var height: Int
        var scalesToFit: Bool
        var pixelSize: CGSize { CGSize(width: width, height: height) }
    }

    /// The region in pixels of its screen, scaled down without distortion to
    /// `maxHeight` when taller (0: no limit). nil when outside the screen.
    /// Width and height are multiples of the screen's scale: the scene, on that screen,
    /// is then a whole number of points, and shows the image without resampling.
    static func geometry(region: CGRect, screen: NSScreen, maxHeight: Int) -> Geometry? {
        let scale = screen.backingScaleFactor
        let step = max(1, Int(scale.rounded()))
        func multiple(_ pixels: Int) -> Int { max(step, pixels / step * step) }
        let bounds = CGRect(origin: .zero, size: screen.frame.size)
        let aligned = pixelAligned(region, scale: scale).intersection(bounds)
        guard !aligned.isNull, aligned.width >= 1, aligned.height >= 1 else { return nil }
        let width = multiple(Int((aligned.width * scale).rounded()))
        let height = multiple(Int((aligned.height * scale).rounded()))
        // The odd pixel dropped at the right and bottom edges, not stretched over the image.
        let source = CGRect(x: aligned.minX, y: aligned.minY,
                            width: CGFloat(width) / scale, height: CGFloat(height) / scale)
        guard maxHeight > 0, height > maxHeight else {
            return Geometry(sourceRect: source, width: width, height: height, scalesToFit: false)
        }
        let fit = CGFloat(maxHeight) / CGFloat(height)
        return Geometry(sourceRect: source, width: multiple(Int((CGFloat(width) * fit).rounded())),
                        height: multiple(maxHeight), scalesToFit: true)
    }

    /// Same rule as CaptureEngine: outward to whole pixels, so the image isn't resampled.
    private static func pixelAligned(_ rect: CGRect, scale: CGFloat) -> CGRect {
        let minX = (rect.minX * scale).rounded(.down) / scale
        let minY = (rect.minY * scale).rounded(.down) / scale
        let maxX = (rect.maxX * scale).rounded(.up) / scale
        let maxY = (rect.maxY * scale).rounded(.up) / scale
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private static func configuration(_ geometry: Geometry, fps: Int) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.sourceRect = geometry.sourceRect
        config.width = geometry.width
        config.height = geometry.height
        config.scalesToFit = geometry.scalesToFit
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, fps)))
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.queueDepth = queueDepth
        config.showsCursor = true
        return config
    }

    /// The whole app left out, like the recorder: the scene and the windows opened
    /// later (popover, settings) stay out of the image. `keeping`: the demo's pattern.
    private static func filter(content: SCShareableContent, display: SCDisplay,
                               keeping: [CGWindowID]) -> SCContentFilter {
        let pid = getpid()
        let kept = content.windows.filter { keeping.contains($0.windowID) }
        if let app = content.applications.first(where: { $0.processID == pid }) {
            return SCContentFilter(display: display, excludingApplications: [app], exceptingWindows: kept)
        }
        let ours = content.windows.filter {
            $0.owningApplication?.processID == pid && !keeping.contains($0.windowID)
        }
        return SCContentFilter(display: display, excludingWindows: ours)
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "RegionShare", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

extension RegionShareController: SCStreamDelegate {
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        let message = error.localizedDescription
        // Stopped from macOS's screen sharing indicator: a stop, not a failure.
        let userStopped = (error as? SCStreamError)?.code == .userStopped
        Task { @MainActor in
            guard stream === self.stream else { return }
            if userStopped {
                await self.stop()
                return
            }
            self.session += 1
            self.scene.close()
            self.stream = nil
            self.relay = nil
            self.screen = nil
            self.currentRegion = nil
            self.sceneParked = false
            self.state = .error(message)
        }
    }
}

/// Receives the stream's frames on its own serial queue and hands the latest one to
/// the main thread, one pass at a time: a frame arriving before that pass runs
/// replaces the one waiting, so a busy main thread skips frames instead of piling them up.
private final class FrameRelay: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "com.mmengual.multitool.regionshare.frames", qos: .userInteractive)
    private let post: @MainActor (CMSampleBuffer) -> Void
    /// Guards the 3 properties below: the stream writes them on `queue`, the pass on the main thread.
    private let lock = NSLock()
    private var waiting: CMSampleBuffer?
    private var passScheduled = false
    private var receivedCount = 0

    init(post: @escaping @MainActor (CMSampleBuffer) -> Void) {
        self.post = post
    }

    /// `--share-demo`: complete frames received.
    var received: Int { lock.withLock { receivedCount } }

    func stream(_ stream: SCStream,
                didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let first = attachments.first,
           let statusRaw = first[.status] as? Int,
           let status = SCFrameStatus(rawValue: statusRaw),
           status != .complete {
            return
        }
        let schedule = lock.withLock {
            receivedCount += 1
            waiting = sampleBuffer
            defer { passScheduled = true }
            return !passScheduled
        }
        guard schedule else { return }
        DispatchQueue.main.async { [self] in
            let buffer = lock.withLock {
                defer {
                    waiting = nil
                    passScheduled = false
                }
                return waiting
            }
            guard let buffer else { return }
            MainActor.assumeIsolated { post(buffer) }
        }
    }
}
