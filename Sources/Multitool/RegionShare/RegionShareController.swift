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

    /// What the filter posted on the running stream shows. nil without a share.
    enum FilterSummary: Equatable {
        case wholeRegion
        /// The apps actually in the filter: checked, listed by ScreenCaptureKit, not Multitool.
        case apps(Int)
        /// Limited to the checked apps, none of them listed: a black image.
        case nothing
    }
    @Published private(set) var filterSummary: FilterSummary?

    /// The switch « Limiter aux apps cochées » and the checked apps.
    struct AppsChoice: Equatable, Sendable {
        var only: Bool
        var apps: [String]
    }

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
    /// `--share-demo`: the windows left in the image, kept for the filter updates.
    private var keeping: [CGWindowID] = []
    /// The choice the filter follows: the settings', or the demo's when `followsSettings` is false.
    private var choice = AppsChoice(only: false, apps: [])
    /// `--share-demo`: stands in for the settings, observed the same way.
    private let demoChoice = CurrentValueSubject<AppsChoice, Never>(AppsChoice(only: false, apps: []))
    /// The filter posted on the running stream, to skip posting an identical one.
    private var appliedFilterKey: String?
    /// Filter updates run one after the other. One waiting gathers the requests made meanwhile.
    private var filterUpdate: Task<Void, Never>?
    private var filterUpdateWaiting = false
    /// The grouping delay of the update waiting: a restriction cancels it.
    private var filterDelay: Task<Void, Never>?
    /// The bundle IDs in the posted filter, limited mode only: an activated app outside it
    /// makes the filter read again.
    private var appliedApps: Set<String> = []
    /// A filter update was asked while the share was starting.
    private var filterStale = false
    /// That request restricted the image: posted as soon as the stream runs.
    private var filterStaleRestricts = false
    /// Checked apps launched during the share, and when: ScreenCaptureKit lists an app
    /// once it has a window, so the filter is read again until it shows up.
    private var launching: [pid_t: Date] = [:]
    private var appsObserver: AnyCancellable?
    private var demoChoiceObserver: AnyCancellable?
    private var workspaceObservers: [NSObjectProtocol] = []
    /// `--share-demo`: what the last filter kept, for the log, and the update passes
    /// ended (posted, identical or failed) and the filters posted.
    private(set) var demoFilter = ""
    private(set) var demoFilterPasses = 0
    private(set) var demoFiltersPosted = 0
    /// `--share-demo`: when the last restriction was asked, and how long until its filter
    /// was posted, in seconds.
    private var demoRestrictionAsked: Date?
    private(set) var demoRestrictionDelay: Double?

    override init() {
        super.init()
        selector.onComplete = { [weak self] rect in
            Task { @MainActor in
                guard let self else { return }
                if let rect, let screen = self.screen {
                    self.followsSettings = true
                    let settings = Settings.shared
                    self.choice = AppsChoice(only: settings.regionShareAppsOnly, apps: settings.regionShareApps)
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
        appsObserver = settings.$regionShareAppsOnly.combineLatest(settings.$regionShareApps)
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] only, apps in
                MainActor.assumeIsolated { self?.choiceChanged(AppsChoice(only: only, apps: apps), fromSettings: true) }
            }
        demoChoiceObserver = demoChoice
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] choice in
                MainActor.assumeIsolated { self?.choiceChanged(choice, fromSettings: false) }
            }
        let center = NSWorkspace.shared.notificationCenter
        let events: [(Notification.Name, AppEvent)] = [(NSWorkspace.didLaunchApplicationNotification, .launched),
                                                       (NSWorkspace.didTerminateApplicationNotification, .terminated),
                                                       (NSWorkspace.didActivateApplicationNotification, .activated)]
        for (name, event) in events {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard let bundleID = app?.bundleIdentifier, let pid = app?.processIdentifier else { return }
                MainActor.assumeIsolated { self?.applicationChanged(bundleID: bundleID, pid: pid, event: event) }
            })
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
        launching = [:]
        appliedFilterKey = nil
        appliedApps = []
        filterSummary = nil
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
    /// `fps`, `maxHeight` and `choice` stand in for the settings, which stay untouched.
    func startDemo(region: CGRect, screen: NSScreen, fps: Int, maxHeight: Int, keeping: [CGWindowID],
                   choice: AppsChoice = AppsChoice(only: false, apps: [])) async {
        guard state == .idle else { return }
        followsSettings = false
        demoChoice.value = choice
        self.choice = choice
        await startStreaming(region: region, screen: screen, fps: fps, maxHeight: maxHeight, keeping: keeping)
    }

    /// `--share-demo`: a change of the switch or of the checked apps, without writing the
    /// settings. Goes through the same observer, grouping and update as the settings.
    func demoChoose(_ choice: AppsChoice) {
        demoChoice.send(choice)
    }

    /// `--share-demo`: the pattern leaves the image, through the same update.
    func demoDropPattern() {
        keeping = []
        scheduleFilterUpdate()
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
        self.keeping = keeping
        filterStale = false
        filterStaleRestricts = false
        appliedApps = []
        launching = [:]
        appliedFilterKey = nil
        filterSummary = nil
        let choice = self.choice

        do {
            guard let geometry = Self.geometry(region: region, screen: screen,
                                               maxHeight: maxHeight) else {
                throw Self.failure("La zone est hors de l'écran")
            }
            guard let displayID = Self.displayID(of: screen) else { throw Self.failure("Écran introuvable") }

            // Before the content is read: the window-by-window fallback of the filter must
            // know the scene. Before the capture starts too: a still region sends a single
            // frame, the scene must be there for it.
            scene.show(imagePixels: geometry.pixelSize, on: screen)
            sceneParked = false
            // Off-screen windows too: the scene, parked or behind, stays excluded.
            var content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard session == self.session else { return }
            let pid = getpid()
            // The demo with checked apps includes Multitool for its pattern, the scene excepted.
            if !content.applications.contains(where: { $0.processID == pid }) || !keeping.isEmpty,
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
            let filter = Self.filter(content: content, display: display, keeping: keeping, choice: choice)
            let stream = SCStream(filter: filter.filter,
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
            appliedFilterKey = filter.key
            appliedApps = filter.apps
            filterSummary = filter.summary
            demoFilter = filter.log
            state = .sharing
            Log.app.info("share started: display \(displayID), \(geometry.width)×\(geometry.height) px, \(fps) images/s, \(filter.log, privacy: .public)")
            // A setting changed while the share was starting: `reconfigure` skipped it.
            let settings = Settings.shared
            if followsSettings, (settings.regionShareFPS, settings.regionShareMaxHeight) != (fps, maxHeight) {
                scheduleReconfiguration(fps: settings.regionShareFPS, maxHeight: settings.regionShareMaxHeight)
            }
            // The checked apps changed, or one was launched or quit, while the share was starting.
            if filterStale || self.choice != choice {
                scheduleFilterUpdate(immediate: filterStaleRestricts || Self.restricts(from: choice, to: self.choice))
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

    // MARK: - Checked apps

    /// The switch or the checked apps changed, in the settings or in the demo.
    private func choiceChanged(_ new: AppsChoice, fromSettings: Bool) {
        guard fromSettings == followsSettings, new != choice else { return }
        let restricts = Self.restricts(from: choice, to: new)
        choice = new
        if demoRestrictionAsked == nil, restricts { demoRestrictionAsked = Date() }
        scheduleFilterUpdate(immediate: restricts)
    }

    /// The switch turned on, or an app unchecked with the switch on: the image loses content.
    private static func restricts(from old: AppsChoice, to new: AppsChoice) -> Bool {
        new.only && (!old.only || !Set(old.apps).isSubset(of: new.apps))
    }

    enum AppEvent: Sendable { case launched, terminated, activated }

    /// A checked app launched or quit during a share limited to the checked apps enters
    /// or leaves the image. An activated checked app missing from the posted filter (no
    /// window until now, or launched before the switch was turned on) is looked for again.
    private func applicationChanged(bundleID: String, pid: pid_t, event: AppEvent) {
        guard isActive, choice.only, choice.apps.contains(bundleID) else { return }
        switch event {
        case .launched:
            launching[pid] = Date()
        case .terminated:
            launching[pid] = nil
        case .activated:
            guard state == .sharing, !appliedApps.contains(bundleID) else { return }
        }
        scheduleFilterUpdate()
    }

    /// The checked apps changed, or an app was launched, quit or activated: the filter is
    /// read again. Requests close together end in a single update, after the one running.
    /// `immediate`, for a restriction: no grouping delay, the waiting update included.
    private func scheduleFilterUpdate(immediate: Bool = false) {
        switch state {
        case .starting:
            filterStale = true
            if immediate { filterStaleRestricts = true }
            return
        case .sharing:
            break
        default:
            return
        }
        guard !filterUpdateWaiting else {
            if immediate { filterDelay?.cancel() }
            return
        }
        filterUpdateWaiting = true
        let previous = filterUpdate
        // A launch, or several switches flipped in a row, come as a burst.
        let delay: Task<Void, Never>? = immediate ? nil : Task { try? await Task.sleep(nanoseconds: 300_000_000) }
        filterDelay = delay
        filterUpdate = Task {
            await previous?.value
            await delay?.value
            filterUpdateWaiting = false
            filterDelay = nil
            await updateFilter()
        }
    }

    /// The running stream takes the filter of the current choice, without stopping.
    /// A filter identical to the one posted is not posted again. On failure, a share of
    /// the whole region keeps its previous filter, a share limited to the checked apps
    /// stops: the previous filter may show an app just unchecked.
    private func updateFilter() async {
        guard state == .sharing, let stream else { return }
        defer { demoFilterPasses += 1 }
        let session = self.session
        let choice = self.choice
        guard let screen, let displayID = Self.displayID(of: screen) else {
            await filterFailed("écran introuvable", choice: choice, session: session)
            return
        }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard session == self.session, stream === self.stream else {
                Log.app.info("share: filter update dropped, the share stopped or restarted meanwhile")
                return
            }
            guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                await filterFailed("écran introuvable", choice: choice, session: session)
                return
            }
            let listed = Set(content.applications.map(\.processID))
            launching = launching.filter { !listed.contains($0.key) && Date().timeIntervalSince($0.value) < 15 }
            let filter = Self.filter(content: content, display: display, keeping: keeping, choice: choice)
            if filter.key != appliedFilterKey {
                try await stream.updateContentFilter(filter.filter)
                guard session == self.session else {
                    Log.app.info("share: filter posted on a share stopped meanwhile")
                    return
                }
                appliedFilterKey = filter.key
                appliedApps = filter.apps
                filterSummary = filter.summary
                demoFilter = filter.log
                demoFiltersPosted += 1
                if let asked = demoRestrictionAsked, choice.only {
                    demoRestrictionDelay = Date().timeIntervalSince(asked)
                    demoRestrictionAsked = nil
                }
                Log.app.info("share filter updated: \(filter.log, privacy: .public)")
            }
        } catch {
            await filterFailed(error.localizedDescription, choice: choice, session: session)
            return
        }
        // A launched app not listed yet: read again in a second, for 15 seconds at most.
        // Outside the chain of updates: a switch flipped meanwhile doesn't wait for it.
        if session == self.session, !launching.isEmpty {
            Task {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if session == self.session { scheduleFilterUpdate() }
            }
        }
    }

    /// Limited to the checked apps, the share stops rather than keep a filter that may
    /// show more than chosen. The whole region keeps its previous filter.
    private func filterFailed(_ reason: String, choice: AppsChoice, session: Int) async {
        Log.app.error("share: filter update failed: \(reason, privacy: .public)")
        guard choice.only, session == self.session else { return }
        // `stop` bumps the session by 1 before its first wait: any other value means a
        // share started meanwhile, whose state must stay.
        let stopped = session + 1
        await stop()
        guard state == .idle, self.session == stopped else { return }
        state = .error("Partage arrêté : l'image n'a pas pu être limitée aux apps cochées (\(reason))")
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

    struct BuiltFilter {
        let filter: SCContentFilter
        let summary: FilterSummary
        /// Equal for 2 filters that keep the same apps and windows.
        let key: String
        let log: String
        /// Bundle IDs of the checked apps in the filter, limited mode only.
        var apps: Set<String> = []
    }

    /// Switch off: the whole screen, as in 0.12.0, whatever the list. Switch on: only the
    /// windows of the checked apps ScreenCaptureKit lists, the rest of the region black,
    /// and nothing at all when none is listed, never the whole screen. Either way Multitool
    /// stays out, matched by process and by bundle ID, even when checked: the scene and
    /// the windows opened later (popover, settings) stay out of the image.
    /// `keeping`: the demo's pattern.
    private static func filter(content: SCShareableContent, display: SCDisplay, keeping: [CGWindowID],
                               choice: AppsChoice) -> BuiltFilter {
        let pid = getpid()
        let ownBundleID = Bundle.main.bundleIdentifier
        func isOurs(_ app: SCRunningApplication?) -> Bool {
            guard let app else { return false }
            return app.processID == pid || (ownBundleID != nil && app.bundleIdentifier == ownBundleID)
        }
        let ourApps = content.applications.filter { isOurs($0) }
        let kept = content.windows.filter { keeping.contains($0.windowID) }
        let ourWindows = content.windows.filter { isOurs($0.owningApplication) && !keeping.contains($0.windowID) }
        func ids<T: BinaryInteger>(_ values: [T]) -> String { values.sorted().map { "\($0)" }.joined(separator: ",") }

        guard choice.only else {
            let log = choice.apps.isEmpty ? "whole region" : "whole region, switch off, \(choice.apps.count) apps checked"
            if !ourApps.isEmpty {
                return BuiltFilter(filter: SCContentFilter(display: display, excludingApplications: ourApps, exceptingWindows: kept),
                                   summary: .wholeRegion,
                                   key: "all|\(ids(ourApps.map(\.processID)))|\(ids(kept.map(\.windowID)))", log: log)
            }
            return BuiltFilter(filter: SCContentFilter(display: display, excludingWindows: ourWindows),
                               summary: .wholeRegion, key: "all-windows|\(ids(ourWindows.map(\.windowID)))", log: log)
        }

        // An app quitting can still be listed: it no longer counts as running.
        let running = Set(NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }.map(\.processIdentifier))
        let shared = content.applications.filter {
            !isOurs($0) && running.contains($0.processID) && choice.apps.contains($0.bundleIdentifier)
        }
        // An app runs as several processes at times: counted once.
        let sharedApps = Set(shared.map(\.bundleIdentifier))
        let summary: FilterSummary = sharedApps.isEmpty ? .nothing : .apps(sharedApps.count)
        var log = sharedApps.isEmpty
            ? "limited, none of the \(choice.apps.count) checked apps listed: black"
            : "limited to \(sharedApps.count) app(s) of \(choice.apps.count) checked: "
                + sharedApps.sorted().joined(separator: ", ")
        let key = "only|\(ids(shared.map(\.processID)))"
        // The demo's pattern is a Multitool window: Multitool comes in, its other windows excepted.
        if !kept.isEmpty, let ours = ourApps.first(where: { $0.processID == pid }) {
            log += ", pattern kept"
            return BuiltFilter(filter: SCContentFilter(display: display, including: shared + [ours], exceptingWindows: ourWindows),
                               summary: summary, key: key + "|\(ids(ourWindows.map(\.windowID)))", log: log,
                               apps: sharedApps)
        }
        return BuiltFilter(filter: SCContentFilter(display: display, including: shared, exceptingWindows: []),
                           summary: summary, key: key, log: log, apps: sharedApps)
    }

    private static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
            .map { CGDirectDisplayID($0.uint32Value) }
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
            self.launching = [:]
            self.appliedFilterKey = nil
            self.appliedApps = []
            self.filterSummary = nil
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
