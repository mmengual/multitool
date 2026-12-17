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
    /// Where the scene is: in front, parked at a screen edge (or behind the other windows
    /// without a free edge), or tucked behind the other windows with the witness window open.
    enum ScenePlace: Equatable {
        case front
        case parked
        case tucked
    }
    @Published private(set) var scenePlace: ScenePlace = .front

    /// What the filter posted on the running stream shows. nil without a share.
    enum FilterSummary: Equatable {
        case wholeRegion
        /// The apps actually in the filter: checked, listed by ScreenCaptureKit, not Multitool.
        case apps(Int)
        /// Limited to the checked apps, none of them listed: a black image.
        case nothing
    }
    @Published private(set) var filterSummary: FilterSummary?

    /// What the running share shows: a region drawn on a screen, or the focused window
    /// among chosen apps. nil without a share.
    enum ShareSource: Equatable {
        case region(CGRect, screen: CGDirectDisplayID)   // lots 1 and 2
        case focus(apps: Set<String>)                    // bundle identifiers
    }
    @Published private(set) var source: ShareSource?
    var isFocusShare: Bool {
        if case .focus = source { return true }
        return false
    }

    /// Focus share: a given window, the frontmost window of an app (the tracker's signal,
    /// resolved when the update runs), or the frontmost window of the chosen apps (the
    /// shown one closed, its app quit), black when there is none. `check`: nothing asked,
    /// the window shown is checked against the list in force (after a change of the list).
    enum FocusTarget: Equatable, Sendable {
        case window(CGWindowID)
        case app(pid_t)
        case frontmost
        case check
    }
    /// Focus share: the name of the app whose window is shown, nil while black.
    @Published private(set) var focusShownApp: String?

    /// The switch « Limiter aux apps cochées » and the checked apps.
    struct AppsChoice: Equatable, Sendable {
        var only: Bool
        var apps: [String]
    }

    /// The frames posted on the scene, on the main thread. The settings and popover
    /// previews subscribe while their view exists.
    let framePublisher = PassthroughSubject<CMSampleBuffer, Never>()
    /// The frame the scene shows, for a preview coming on screen.
    var latestFrame: CMSampleBuffer? { scene.shownBuffer }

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
    /// Filter updates asked again because the posted filter lists Multitool's windows and
    /// ScreenCaptureKit didn't list the witness yet.
    private var witnessListingTries = 0

    /// Focus share: the fixed image size, set once at the start.
    private var focusImage = CGSize.zero
    /// Focus share: the window in the filter posted, nil for the black image.
    private var focusShown: CGWindowID? {
        didSet {
            guard focusShown != oldValue else { return }
            focusShownPID = focusShown.flatMap(Self.ownerPID)
            focusShownBundleID = focusShownPID.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
            demoShownHistory.append((Date(), focusShown, focusShownPID))
            if demoShownHistory.count > 200 { demoShownHistory.removeFirst(100) }
        }
    }
    /// Focus share: the last target asked and not handled yet. The last request wins.
    private var focusWanted: FocusTarget?
    /// Focus share: updates run one after the other, one waiting at most.
    private var focusUpdate: Task<Void, Never>?
    private var focusUpdateWaiting = false
    /// Focus share: the update waiting skips the grouping delay, and that delay while it runs.
    private var focusSkipGrouping = false
    private var focusDelay: Task<Void, Never>?
    /// Focus share: when the oldest request not handled yet was made.
    private var focusAsked: Date?
    /// Focus share: the focus signals, and the check that the window shown still exists.
    /// Both live from the start of the share to its stop or failure.
    private var focusTracker: FocusTracker?
    private var focusWatch: Timer?
    /// Focus share: when the stream was last restarted for a stop the window shown going
    /// away doesn't explain.
    private var lastFocusRestart: Date?
    /// Focus share: the process of the window shown, and when that window or its app was
    /// last seen going away.
    private var focusShownPID: pid_t?
    /// Focus share: the app of the window shown, read when it was posted: what is known of
    /// it when the content can't be read.
    private var focusShownBundleID: String?
    /// Focus share: the session of the stream restart running, nil without one.
    private var focusRestartSession: Int?
    private var shownWentAt: Date?
    /// `--share-demo`: focus update passes ended (posted, identical, refused or failed),
    /// windows posted, and the last delays in seconds: from the request to the filter
    /// posted, and of `updateContentFilter` alone.
    private(set) var demoFocusPasses = 0
    private(set) var demoFocusPosted = 0
    private(set) var demoFocusDelay: Double?
    private(set) var demoFocusCallDelay: Double?
    /// `--share-demo`: streams restarted after the window shown went with its app, and
    /// the last restart's duration in seconds.
    private(set) var demoFocusRestarts = 0
    private(set) var demoFocusRestartDelay: Double?
    /// `--share-demo`: the last read of `SCShareableContent` in a focus update, in seconds.
    private(set) var demoFocusReadDelay: Double?
    private(set) var demoFocusLog = ""
    /// `--share-demo`: each change of the window in the focus filter, with its process.
    private(set) var demoShownHistory: [(at: Date, window: CGWindowID?, pid: pid_t?)] = []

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
        scene.onWitnessClick = { [weak self] in self?.showScene() }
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
        resetFocus()
        let stream = self.stream
        self.stream = nil
        relay = nil
        scene.close()
        screen = nil
        currentRegion = nil
        source = nil
        scenePlace = .front
        state = .idle
        if let stream {
            try? await stream.stopCapture()
        }
    }

    /// Tucked: in front again first, then parked. The witness closes.
    func parkScene() {
        guard state == .sharing else { return }
        let from = scenePlace
        scene.untuck()
        scene.park()
        scenePlace = .parked
        Log.app.info("share scene: parked, from \(String(describing: from), privacy: .public)")
    }

    /// Tucked: in front at its place, not centered, the witness closed. Otherwise
    /// centered in front, as from the parked place.
    func showScene() {
        guard state == .sharing else { return }
        let from = scenePlace
        if from == .tucked {
            scene.untuck()
        } else {
            scene.bringForward()
        }
        scenePlace = .front
        Log.app.info("share scene: shown, from \(String(describing: from), privacy: .public)")
    }

    /// Behind the other windows, at its size, the witness window open. Parked, the scene
    /// comes back to the center first: tucked always means at its place in front, behind.
    func tuckScene() {
        guard state == .sharing, scenePlace != .tucked else { return }
        let from = scenePlace
        if from == .parked { scene.bringForward() }
        scene.tuck()
        scenePlace = .tucked
        Log.app.info("share scene: tucked, from \(String(describing: from), privacy: .public), witness \(self.scene.witness?.windowNumber ?? 0)")
        // The fallback filter lists Multitool's windows when it is posted: the witness
        // gets in the list through a new filter.
        witnessListingTries = 0
        scheduleFilterUpdate(immediate: true)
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

    /// `--share-demo --share-focus`: a focus share without the picker. `fps` and
    /// `maxHeight` stand in for the settings, which stay untouched.
    func startFocusDemo(apps: Set<String>, screen: NSScreen, fps: Int, maxHeight: Int) async {
        guard state == .idle else { return }
        followsSettings = false
        await startFocusStreaming(apps: apps, screen: screen, fps: fps, maxHeight: maxHeight)
    }

    /// `--share-demo`: the running stream, to tell whether a change kept it.
    var demoStream: ObjectIdentifier? { stream.map(ObjectIdentifier.init) }

    /// `--share-demo`: the window in the focus filter, nil for black.
    var demoFocusShown: CGWindowID? { focusShown }

    /// `--share-demo`: the focus tracker of the running share.
    var demoTracker: FocusTracker? { focusTracker }

    /// `--share-demo`: the scale of the scene's screen.
    var demoSceneScale: CGFloat { scene.window?.backingScaleFactor ?? 1 }

    /// `--share-demo`: the scene's frame, in screen points.
    var sceneFrame: NSRect? { scene.window?.frame }

    /// `--share-demo`: the witness window, open while the scene is tucked.
    var demoWitness: WitnessWindow? { scene.witness }

    /// `--share-demo`: times the tucked scene was sent back after Multitool became active.
    var demoSentBackOnActivation: Int { scene.sentBackOnActivation }

    /// `--share-demo --share-focus`: a restart of the focus stream, as after a stop the
    /// window shown going away doesn't explain. One per 5 s at most, or the share stops.
    func demoRestartFocusStream() async {
        await restartFocusStream(after: "relance simulée par la démo")
    }

    /// `--share-demo`: the running stream stops with an error, through the delegate's path.
    func demoFailStream() {
        guard let stream else { return }
        let error = NSError(domain: "RegionShareDemo", code: -1,
                            userInfo: [NSLocalizedDescriptionKey: "erreur simulée par la démo"])
        self.stream(stream, didStopWithError: error)
    }

    /// `--share-demo`: whether the window server still lists a window.
    static func demoWindowListed(_ id: CGWindowID) -> Bool { windowExists(id) }

    // MARK: - Streaming setup

    /// The scene shows 1 and the stream writes in another. A layer macOS stops drawing can
    /// keep 1 more, and the stream freezes without an error when none is left: 2 to spare.
    private static let queueDepth = 5

    private func startStreaming(region: CGRect, screen: NSScreen, fps: Int, maxHeight: Int,
                                keeping: [CGWindowID] = []) async {
        session += 1
        let session = self.session
        state = .starting
        currentRegion = region
        self.screen = screen
        resetFocus()
        source = Self.displayID(of: screen).map { .region(region, screen: $0) }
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
            scenePlace = .front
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
            source = nil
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
        if case .focus = source {
            await reconfigureFocus(fps: fps, maxHeight: maxHeight)
            return
        }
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
        scene.resize(imagePixels: geometry.pixelSize, parked: scenePlace == .parked)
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
        // A focus share never takes a region filter: the checked apps don't concern it.
        guard case .region = source else { return }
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
        guard state == .sharing, case .region = source, let stream else { return }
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
            // A filter that lists Multitool's windows takes the witness once ScreenCaptureKit
            // lists it, after a pass of the window server: read again in half a second.
            if filter.listsOurWindows, let witness = scene.witness?.windowNumber,
               !content.windows.contains(where: { $0.windowID == CGWindowID(witness) }), witnessListingTries < 6 {
                witnessListingTries += 1
                Log.app.info("share: witness not listed yet by ScreenCaptureKit, filter read again in 0.5 s")
                Task {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    if session == self.session { scheduleFilterUpdate(immediate: true) }
                }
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

    // MARK: - Focus share

    /// Grouping of the focus requests: a switch of app sends several signals in a row.
    private static let focusGrouping: UInt64 = 100_000_000

    /// « Partager des apps »: the scene shows the frontmost window of `apps`, in an image
    /// of fixed size, then the windows `requestFocus` asks for. The scene opens on the
    /// screen under the pointer.
    func startFocusShare(apps: Set<String>) async {
        switch state {
        case .idle, .error: break
        default: return
        }
        followsSettings = true
        let settings = Settings.shared
        await startFocusStreaming(apps: apps, screen: CaptureEngine.targetScreen(),
                                  fps: settings.regionShareFPS, maxHeight: settings.regionShareMaxHeight)
    }

    /// The path of every change of the window shown, the focus tracker's included.
    /// Requests close together end in a single update, after the one running, and the
    /// last request wins. A request made while the share starts is handled once it runs.
    /// `immediate`: the update waiting skips the 100 ms of grouping, still after the one
    /// running.
    func requestFocus(_ target: FocusTarget, immediate: Bool = false) {
        guard case .focus = source else { return }
        if focusAsked == nil { focusAsked = Date() }
        focusWanted = target
        if immediate {
            focusSkipGrouping = true
            focusDelay?.cancel()
        }
        guard state == .sharing, !focusUpdateWaiting else { return }
        focusUpdateWaiting = true
        let previous = focusUpdate
        let session = self.session
        focusUpdate = Task {
            await previous?.value
            guard session == self.session else { return }
            if !focusSkipGrouping {
                let delay = Task<Void, Never> { try? await Task.sleep(nanoseconds: Self.focusGrouping) }
                focusDelay = delay
                await delay.value
                focusDelay = nil
            }
            guard session == self.session else { return }
            focusUpdateWaiting = false
            focusSkipGrouping = false
            await updateFocus()
        }
    }

    /// « Appliquer » of the picker during a share of apps: the list changes without
    /// stopping the share. Refused outside the sharing state of a share of apps and for an
    /// empty list. The list is replaced in `source`, in the tracker and in the setting,
    /// then a check of the image is always queued, immediate: the update pass decides
    /// whether the window shown may stay (see `updateFocus`).
    @discardableResult
    func updateFocusApps(_ apps: Set<String>) -> Bool {
        guard state == .sharing, case .focus(let old) = source else {
            Log.app.error("share focus: list change refused, no share of apps running")
            return false
        }
        guard !apps.isEmpty else {
            Log.app.error("share focus: list change refused, no app")
            return false
        }
        source = .focus(apps: apps)
        if followsSettings { Settings.shared.regionShareFocusApps = apps.sorted() }
        focusTracker?.update(apps: apps)
        // A restart running: the scene keeps the old stream's last image until the new
        // one's first, maybe of an app just removed. Black meanwhile, the new stream reads
        // the list after its waits.
        if focusRestartSession == session, !old.subtracting(apps).isEmpty {
            postBlackFrame()
            Log.app.info("share focus: list changed during a restart, black posted meanwhile")
        }
        Log.app.info("share focus: list changed, \(old.count) app(s) then \(apps.count), \(old.subtracting(apps).count) removed, \(apps.subtracting(old).count) added")
        requestFocus(focusWanted ?? .check, immediate: true)
        return true
    }

    /// The window of the chosen apps that is the most in front: first in the window
    /// server's order among the windows on screen, normal level, at least 100 × 100
    /// points, never Multitool's. nil when there is none.
    static func frontmostWindow(of apps: Set<String>) -> CGWindowID? {
        frontmostWindows(of: apps).first
    }

    /// `process`: only the windows of that process.
    private static func frontmostWindows(of apps: Set<String>, process: pid_t? = nil) -> [CGWindowID] {
        let pid = getpid()
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[CFString: Any]] else { return [] }
        return list.compactMap { info -> CGWindowID? in
            guard (info[kCGWindowLayer] as? Int) == 0,
                  let owner = info[kCGWindowOwnerPID] as? pid_t, owner != pid,
                  process == nil || owner == process,
                  let number = (info[kCGWindowNumber] as? NSNumber)?.uint32Value,
                  let bounds = (info[kCGWindowBounds] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }),
                  bounds.width >= 100, bounds.height >= 100,
                  let bundleID = NSRunningApplication(processIdentifier: owner)?.bundleIdentifier,
                  apps.contains(bundleID)
            else { return nil }
            return number
        }
    }

    /// The only gate into a focus filter: a window of a chosen app still running, normal
    /// level, never Multitool's.
    private static func isShareable(_ window: SCWindow, apps: Set<String>) -> Bool {
        guard let app = window.owningApplication,
              apps.contains(app.bundleIdentifier),
              app.processID != getpid(),
              app.bundleIdentifier != Bundle.main.bundleIdentifier,
              window.windowLayer == 0,
              let running = NSRunningApplication(processIdentifier: app.processID), !running.isTerminated
        else { return false }
        return true
    }

    /// The frontmost window of the chosen apps that ScreenCaptureKit lists and that passes
    /// the gate. nil: black.
    private static func frontmostShareable(content: SCShareableContent, apps: Set<String>,
                                           process: pid_t? = nil) -> SCWindow? {
        for id in frontmostWindows(of: apps, process: process) {
            if let window = content.windows.first(where: { $0.windowID == id }), isShareable(window, apps: apps) {
                return window
            }
        }
        return nil
    }

    /// A window alone, wherever it is and whatever covers it, or nothing: a display
    /// filter that includes no app, never the screen's content. nil without any display.
    private func focusFilter(_ window: SCWindow?, content: SCShareableContent) -> (filter: SCContentFilter, log: String)? {
        if let window {
            let name = window.owningApplication?.applicationName ?? "?"
            return (SCContentFilter(desktopIndependentWindow: window),
                    "window \(window.windowID) of \(name), \(Int(window.frame.width))×\(Int(window.frame.height)) points")
        }
        let displayID = screen.flatMap(Self.displayID(of:))
        guard let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first
        else { return nil }
        return (SCContentFilter(display: display, including: [], exceptingWindows: []),
                "no window of the chosen apps: black")
    }

    /// 16:9 from the height limit: 1920 × 1080 for 1080, 2560 × 1440 for 1440 and « Écran ».
    static func focusImageSize(maxHeight: Int) -> CGSize {
        maxHeight > 0 && maxHeight <= 1080 ? CGSize(width: 1920, height: 1080) : CGSize(width: 2560, height: 1440)
    }

    private func startFocusStreaming(apps: Set<String>, screen: NSScreen, fps: Int, maxHeight: Int) async {
        session += 1
        let session = self.session
        state = .starting
        currentRegion = nil
        self.screen = screen
        keeping = []
        filterStale = false
        filterStaleRestricts = false
        appliedApps = []
        launching = [:]
        appliedFilterKey = nil
        filterSummary = nil
        resetFocus()
        source = .focus(apps: apps)
        let size = Self.focusImageSize(maxHeight: maxHeight)
        focusImage = size

        do {
            guard !apps.isEmpty else { throw Self.failure("Aucune app choisie") }
            // The scene takes its size once: the visio app shares it at that size.
            scene.show(imagePixels: size, on: screen, centersContent: true)
            scenePlace = .front
            // A focus change during the start is replayed once the stream runs.
            startFocusFollowing(apps: apps, session: session)
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            // The list in force after the wait.
            guard session == self.session, case .focus(let apps) = source else { return }
            let window = Self.frontmostShareable(content: content, apps: apps)
            guard let built = focusFilter(window, content: content) else { throw Self.failure("Écran introuvable") }

            let relay = FrameRelay { [weak self] buffer in
                guard let self, self.session == session else { return }
                self.post(buffer)
            }
            let stream = SCStream(filter: built.filter,
                                  configuration: Self.focusConfiguration(size, fps: fps),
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
            focusShown = window?.windowID
            focusShownApp = window?.owningApplication?.applicationName
            demoFocusLog = built.log
            state = .sharing
            if window == nil { postBlackFrame() }
            Log.app.info("share started on the focus of \(apps.count) app(s): \(Int(size.width))×\(Int(size.height)) px, \(fps) images/s, \(built.log, privacy: .public)")
            let settings = Settings.shared
            if followsSettings, settings.regionShareFPS != fps {
                scheduleReconfiguration(fps: settings.regionShareFPS, maxHeight: settings.regionShareMaxHeight)
            }
            // The list changed during `startCapture` (not possible today, the change needs
            // the sharing state): the window posted is checked at once.
            if case .focus(let now) = source, now != apps {
                requestFocus(focusWanted ?? .check, immediate: true)
            } else if let wanted = focusWanted {
                // A window asked while the share was starting.
                requestFocus(wanted)
            }
        } catch {
            guard session == self.session else { return }
            stream = nil
            relay = nil
            scene.close()
            self.screen = nil
            resetFocus()
            source = nil
            state = .error(error.localizedDescription)
        }
    }

    /// Posts the target asked, through the gate: only a window of a chosen app, never a
    /// screen, a region or another app. A window refused leaves the image as it is.
    /// `.frontmost` without any window of the chosen apps posts black. On failure, the
    /// window shown stays while it exists, otherwise black.
    /// Invariant of every pass, whatever the target: the window shown must pass the gate
    /// with the list in force, read after the wait. Otherwise the target becomes the
    /// frontmost window of the chosen apps, black without one: a refused window, an app
    /// without a window or a check never keep a window of an app removed from the list.
    private func updateFocus() async {
        guard state == .sharing, case .focus = source, let stream,
              let target = focusWanted else { return }
        defer { demoFocusPasses += 1 }
        focusWanted = nil
        let asked = focusAsked
        focusAsked = nil
        let session = self.session
        let content: SCShareableContent
        let read = Date()
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            await focusFailed(error.localizedDescription, session: session)
            return
        }
        demoFocusReadDelay = Date().timeIntervalSince(read)
        // The list in force after the wait: it may have changed during the read.
        guard session == self.session, stream === self.stream, case .focus(let apps) = source else {
            Log.app.info("share: focus update dropped, the share stopped or restarted meanwhile")
            return
        }
        var window: SCWindow?
        /// Why the image would stay as it is, nil when the target gives a window or black.
        var kept: String?
        switch target {
        case .window(let id):
            if let found = content.windows.first(where: { $0.windowID == id }), Self.isShareable(found, apps: apps) {
                window = found
            } else {
                kept = "window \(id) refused: not a listed window of a chosen app"
                Log.app.info("share focus: window \(id) refused, not a listed window of a chosen app")
            }
        case .app(let pid):
            // Decision n° 1645: an app outside the chosen ones, or a chosen app without a
            // window on screen, changes nothing.
            if let found = Self.frontmostShareable(content: content, apps: apps, process: pid) {
                window = found
            } else {
                kept = "pid \(pid): no window of a chosen app"
            }
        case .frontmost:
            window = Self.frontmostShareable(content: content, apps: apps)
        case .check:
            kept = "check"
        }
        if let kept {
            let shownPasses = focusShown.map { id in
                content.windows.first(where: { $0.windowID == id }).map { Self.isShareable($0, apps: apps) } ?? false
            } ?? true
            guard !shownPasses else {
                demoFocusLog = kept + ", image kept"
                return
            }
            window = Self.frontmostShareable(content: content, apps: apps)
            Log.app.info("share focus: \(kept, privacy: .public), window shown \(self.focusShown ?? 0) outside the list in force: \(window.map { "window \($0.windowID)" } ?? "black", privacy: .public)")
        }
        guard window?.windowID != focusShown else { return }
        guard let built = focusFilter(window, content: content) else {
            await focusFailed("écran introuvable", session: session)
            return
        }
        let call = Date()
        do {
            try await stream.updateContentFilter(built.filter)
        } catch {
            await focusFailed(error.localizedDescription, session: session)
            return
        }
        guard session == self.session else {
            Log.app.info("share: focus filter posted on a share stopped meanwhile")
            return
        }
        focusShown = window?.windowID
        focusShownApp = window?.owningApplication?.applicationName
        if window == nil { postBlackFrame() }
        demoFocusPosted += 1
        demoFocusCallDelay = Date().timeIntervalSince(call)
        demoFocusDelay = asked.map { Date().timeIntervalSince($0) }
        demoFocusLog = built.log
        Log.app.info("share focus: \(built.log, privacy: .public)")
    }

    /// The window shown stays while it still passes the gate with the list in force, read
    /// after the wait. Otherwise (gone, or its app removed from the list) black takes its
    /// place. If black can't be posted either: a window gone makes the stream restart (lot
    /// 3), a window still there stops the share with its message, never kept in the image.
    /// Content unreadable: the decision rests on what is known, the list in force and the
    /// app of the window shown read when it was posted. A window of an app still chosen
    /// that still exists stays (lot 3), a window of an app removed takes black.
    private func focusFailed(_ reason: String, session: Int) async {
        Log.app.error("share: focus update failed: \(reason, privacy: .public)")
        guard session == self.session, let stream, focusShown != nil else { return }
        let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard session == self.session, stream === self.stream, case .focus(let apps) = source,
              let shown = focusShown else { return }
        let gone = !Self.windowExists(shown)
        let removed = !(focusShownBundleID.map(apps.contains) ?? false)
        if let content {
            if let window = content.windows.first(where: { $0.windowID == shown }), Self.isShareable(window, apps: apps) {
                Log.app.info("share focus: window \(shown) kept after a failure, it passes the list in force")
                return
            }
        } else if !removed, !gone {
            Log.app.info("share focus: window \(shown) kept after a failure, content unreadable, its app is still chosen")
            return
        }
        do {
            guard let content else { throw Self.failure("contenu partageable illisible") }
            guard let black = focusFilter(nil, content: content) else { throw Self.failure("écran introuvable") }
            try await stream.updateContentFilter(black.filter)
            guard session == self.session else { return }
            focusShown = nil
            focusShownApp = nil
            postBlackFrame()
            demoFocusLog = black.log
            Log.app.info("share focus: window \(shown) \(gone ? "gone" : "outside the list", privacy: .public) after a failure, black posted")
        } catch {
            Log.app.error("share: black image not posted: \(error.localizedDescription, privacy: .public)")
            guard session == self.session else { return }
            if gone {
                // A stream that takes no filter is replaced: it can't stay on a window gone.
                await restartFocusStream(after: error.localizedDescription)
                return
            }
            let stopped = session + 1
            await stop()
            guard state == .idle, self.session == stopped else { return }
            state = .error(removed
                ? "Partage arrêté : l'image n'a pas pu quitter une app retirée (\(error.localizedDescription))"
                : "Partage arrêté : la fenêtre montrée n'a pas pu être remplacée par l'image noire (\(error.localizedDescription))")
        }
    }

    /// The stream stopped, or took no filter at all: on macOS 27.2, the app of the window
    /// shown quitting stops the stream (« Impossible de trouver des écrans ou des fenêtres à
    /// capturer »), a window closed doesn't. A new stream starts in the same scene, on the
    /// frontmost window of the chosen apps, black without one: the visio app keeps sharing
    /// the scene, which shows its last image meanwhile. The tracker and the watch restart
    /// with the new session, so nothing of the stopped stream reaches the new one. A 2nd
    /// stop within 5 s that the window shown going away doesn't explain stops the share.
    private func restartFocusStream(after message: String) async {
        guard state == .sharing, case .focus(let apps) = source else { return }
        // A stop the window shown going away explains always restarts: each one needs a
        // window or an app that goes. The others stop the share at the 2nd within 5 s.
        let explained = stopExplained()
        if !explained {
            if let last = lastFocusRestart, Date().timeIntervalSince(last) < 5 {
                Log.app.error("share focus: stream stopped again within 5 s, unexplained: \(message, privacy: .public)")
                let stopped = session + 1
                await stop()
                guard state == .idle, self.session == stopped else { return }
                state = .error("Partage arrêté : la capture s'est arrêtée 2 fois en 5 s (\(message))")
                return
            }
            lastFocusRestart = Date()
        }
        Log.app.info("share focus: restart, \(explained ? "the window shown went away" : "unexplained stop", privacy: .public)")
        // The scene keeps the last image until the new stream's first one: an app removed
        // from the list leaves it now, black in its place.
        let shownRemoved = focusShown != nil && !(focusShownBundleID.map(apps.contains) ?? false)
        shownWentAt = nil
        focusTracker?.stop()
        focusTracker = nil
        focusWatch?.invalidate()
        focusWatch = nil
        session += 1
        let session = self.session
        let asked = Date()
        let old = stream
        stream = nil
        relay = nil
        focusShown = nil
        focusShownApp = nil
        focusUpdateWaiting = false
        focusSkipGrouping = false
        focusRestartSession = session
        defer { if focusRestartSession == session { focusRestartSession = nil } }
        if shownRemoved { postBlackFrame() }
        startFocusFollowing(apps: apps, session: session)
        do {
            try? await old?.stopCapture()
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            // The list in force after the waits: it may have changed meanwhile.
            guard session == self.session, case .focus(let apps) = source else { return }
            let window = Self.frontmostShareable(content: content, apps: apps)
            guard let built = focusFilter(window, content: content) else { throw Self.failure("Écran introuvable") }
            let relay = FrameRelay { [weak self] buffer in
                guard let self, self.session == session else { return }
                self.post(buffer)
            }
            let stream = SCStream(filter: built.filter,
                                  configuration: Self.focusConfiguration(focusImage, fps: applied.fps),
                                  delegate: self)
            try stream.addStreamOutput(relay, type: .screen, sampleHandlerQueue: relay.queue)
            // Before the stream is published: an update posted during `startCapture` keeps its window.
            focusShown = window?.windowID
            focusShownApp = window?.owningApplication?.applicationName
            self.stream = stream
            self.relay = relay
            try await stream.startCapture()
            guard session == self.session else {
                try? await stream.stopCapture()
                return
            }
            if window == nil, focusShown == nil { postBlackFrame() }
            demoFocusLog = built.log
            demoFocusRestarts += 1
            demoFocusRestartDelay = Date().timeIntervalSince(asked)
            Log.app.info("share focus: stream restarted after « \(message, privacy: .public) »: \(built.log, privacy: .public)")
            // The list changed during `startCapture`: the window posted is checked at once.
            if case .focus(let now) = source, now != apps {
                requestFocus(focusWanted ?? .check, immediate: true)
            } else if let wanted = focusWanted {
                requestFocus(wanted)
            }
        } catch {
            guard session == self.session else { return }
            Log.app.error("share focus: stream not restarted: \(error.localizedDescription, privacy: .public)")
            let stopped = session + 1
            await stop()
            guard state == .idle, self.session == stopped else { return }
            state = .error("Partage arrêté : la fenêtre partagée n'a pas pu être remplacée (\(error.localizedDescription))")
        }
    }

    /// Black posted: the black filter sends no frame while nothing moves on it (measured on
    /// macOS 27.2), and the scene and the previews would keep the last image of the window
    /// gone. A black frame of the image size takes its place.
    /// Posted again 0.3 s later while still black: a frame of the window gone, waiting in
    /// the relay, may come after the first one.
    private func postBlackFrame() {
        guard let buffer = Self.blackFrame(size: focusImage) else {
            Log.app.error("share focus: black frame not built")
            return
        }
        post(buffer)
        let session = self.session
        Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard session == self.session, state == .sharing, focusShown == nil else { return }
            post(buffer)
        }
    }

    /// Transparent black, as the black filter's pixels: the scene shows it over its black layer.
    private static func blackFrame(size: CGSize) -> CMSampleBuffer? {
        guard size.width >= 1, size.height >= 1 else { return nil }
        var pixels: CVPixelBuffer?
        // IOSurface-backed: the scene shows frames as IOSurfaces.
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()] as CFDictionary
        guard CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA,
                                  attributes, &pixels) == kCVReturnSuccess, let pixels else { return nil }
        CVPixelBufferLockBaseAddress(pixels, [])
        if let base = CVPixelBufferGetBaseAddress(pixels) {
            memset(base, 0, CVPixelBufferGetDataSize(pixels))
        }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixels,
                                                           formatDescriptionOut: &format) == noErr,
              let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixels, formatDescription: format,
                                                       sampleTiming: &timing, sampleBufferOut: &sample) == noErr,
              let sample else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let first = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(first, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }

    /// The stream stop follows the window shown going away: gone now, its app no longer
    /// running, or seen going within the last 2 s (the watch may have posted another
    /// window just before the stop). A sighting explains one stop only.
    private func stopExplained() -> Bool {
        if let shown = focusShown {
            if !Self.windowExists(shown) { return true }
            if let pid = focusShownPID, NSRunningApplication(processIdentifier: pid).map({ $0.isTerminated }) ?? true {
                return true
            }
        }
        defer { shownWentAt = nil }
        return shownWentAt.map { Date().timeIntervalSince($0) < 2 } ?? false
    }

    private static func ownerPID(_ id: CGWindowID) -> pid_t? {
        guard let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[CFString: Any]])?.first
        else { return nil }
        return info[kCGWindowOwnerPID] as? pid_t
    }

    private static func windowExists(_ id: CGWindowID) -> Bool {
        guard let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[CFString: Any]] else { return false }
        return !list.isEmpty
    }

    /// A setting changed during a focus share: the rate follows, the image size doesn't.
    private func reconfigureFocus(fps: Int, maxHeight: Int) async {
        guard state == .sharing, let stream else { return }
        do {
            try await stream.updateConfiguration(Self.focusConfiguration(focusImage, fps: fps))
        } catch {
            Log.app.error("share: configuration update failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        guard stream === self.stream else { return }
        applied = (fps, maxHeight)
        Log.app.info("share reconfigured: \(fps) images/s, image size kept")
    }

    /// The tracker and the check of the window shown, for the session starting. Their
    /// calls carry the session: a late call never reaches a later share.
    private func startFocusFollowing(apps: Set<String>, session: Int) {
        let tracker = FocusTracker(apps: apps) { [weak self] signal in
            guard let self, self.session == session else { return }
            switch signal {
            case .app(let pid): self.requestFocus(.app(pid))
            case .quit(let pid):
                if pid == self.focusShownPID { self.shownWentAt = Date() }
                self.checkShownWindow()
            }
        }
        focusTracker = tracker
        tracker.start()
        focusWatch = Timer.scheduledTimer(withTimeInterval: Self.focusWatchInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.session == session else { return }
                self.checkShownWindow()
            }
        }
    }

    /// How often the window shown is checked: closed, or its app quit.
    private static let focusWatchInterval: TimeInterval = 0.5

    /// The window shown is gone: the frontmost window of the chosen apps takes its place,
    /// black without one. The share goes on.
    private func checkShownWindow() {
        guard state == .sharing, case .focus = source, let shown = focusShown, !Self.windowExists(shown),
              focusWanted == nil else { return }
        shownWentAt = Date()
        Log.app.info("share focus: window \(shown) gone")
        requestFocus(.frontmost)
    }

    private func resetFocus() {
        focusTracker?.stop()
        focusTracker = nil
        focusWatch?.invalidate()
        focusWatch = nil
        lastFocusRestart = nil
        shownWentAt = nil
        focusImage = .zero
        focusShown = nil
        focusShownApp = nil
        focusWanted = nil
        focusAsked = nil
        focusUpdateWaiting = false
        focusSkipGrouping = false
        focusDelay?.cancel()
        focusDelay = nil
    }

    /// The window fitted whole in the fixed image, without distortion.
    private static func focusConfiguration(_ size: CGSize, fps: Int) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.width = Int(size.width)
        config.height = Int(size.height)
        config.scalesToFit = true
        config.preservesAspectRatio = true
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, fps)))
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.queueDepth = queueDepth
        config.showsCursor = true
        return config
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
        /// Multitool's windows are left out one by one, as listed when the filter is built:
        /// a window opened later isn't, unless a new filter is built.
        var listsOurWindows = false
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
                               summary: .wholeRegion, key: "all-windows|\(ids(ourWindows.map(\.windowID)))", log: log,
                               listsOurWindows: true)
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
                               apps: sharedApps, listsOurWindows: true)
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
        let code = (error as NSError).code
        Task { @MainActor in
            guard stream === self.stream else { return }
            Log.app.error("share: stream stopped: \(message, privacy: .public) (\(code))")
            if userStopped {
                await self.stop()
                return
            }
            // Focus share: the window shown went with its app, the stream with it. The
            // watch may have posted another window meanwhile: the cause isn't checked.
            if case .focus = self.source {
                await self.restartFocusStream(after: message)
                return
            }
            self.session += 1
            self.launching = [:]
            self.appliedFilterKey = nil
            self.appliedApps = []
            self.filterSummary = nil
            self.resetFocus()
            self.scene.close()
            self.stream = nil
            self.relay = nil
            self.screen = nil
            self.currentRegion = nil
            self.source = nil
            self.scenePlace = .front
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
