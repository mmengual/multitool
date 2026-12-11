import AppKit
import Combine

/// Wires the screenshot pieces to the settings: the 4 global shortcuts only
/// exist while the module is enabled. Captures stay on disk when it is off.
@MainActor
final class ScreenshotModule {
    static let shared = ScreenshotModule()
    private var cancellables: Set<AnyCancellable> = []
    /// nil until the settings were applied once.
    private var enabled: Bool?
    /// One capture at a time, from the shortcut press to the image in the store.
    /// A recording holds it from the selector to the movie in the store.
    private var busy = false
    /// Counts switch-offs: a capture that sees it change mid-way doesn't reopen the window.
    private var switchOffs = 0
    /// Its own selector: Region Share keeps its own state and minimum size.
    private let selector = RegionSelector()
    private let recorder = CaptureRecorder.shared
    /// The recording in progress, from its start to the movie in the store.
    private var recording: Recording?

    private struct Recording {
        /// The captures window was visible before: it comes back on a failure.
        let reopen: Bool
        let generation: Int
        var stopping = false
    }

    private enum HotKeyName {
        static let fullScreen = "screenshot.fullScreen"
        static let region = "screenshot.region"
        static let gallery = "screenshot.gallery"
        static let record = "screenshot.record"
    }

    func start() {
        let s = Settings.shared
        Publishers.CombineLatest4(s.$screenshotEnabled, s.$screenshotFullScreenHotKey,
                                  s.$screenshotRegionHotKey, s.$screenshotGalleryHotKey)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] enabled, fullScreen, region, gallery in
                self?.apply(enabled: enabled, fullScreen: fullScreen, region: region, gallery: gallery)
            }
            .store(in: &cancellables)
        // CombineLatest4 is full: the 4th shortcut has its own subscription.
        s.$screenshotEnabled.combineLatest(s.$screenshotRecordHotKey)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] enabled, record in
                if enabled {
                    HotKeyCenter.shared.register(HotKeyName.record, combo: record) { [weak self] in self?.toggleRecording() }
                } else {
                    HotKeyCenter.shared.unregister(HotKeyName.record)
                }
            }
            .store(in: &cancellables)
        recorder.onInterrupted = { [weak self] in self?.stopRecording() }
    }

    func stop() {
        if CaptureStore.isLoaded { CaptureStore.shared.saveNow() }
    }

    private func apply(enabled: Bool, fullScreen: KeyCombo?, region: KeyCombo?, gallery: KeyCombo?) {
        let wasEnabled = self.enabled
        self.enabled = enabled
        let center = HotKeyCenter.shared
        if enabled {
            if wasEnabled != true { CaptureStore.shared.prune() }
            center.register(HotKeyName.fullScreen, combo: fullScreen) { [weak self] in self?.captureFullScreen() }
            center.register(HotKeyName.region, combo: region) { [weak self] in self?.captureRegion() }
            center.register(HotKeyName.gallery, combo: gallery) { [weak self] in self?.openGallery() }
        } else {
            center.unregister(HotKeyName.fullScreen)
            center.unregister(HotKeyName.region)
            center.unregister(HotKeyName.gallery)
            // Only on a switch-off: at launch, `--captures` may have opened the window.
            if wasEnabled == true {
                switchOffs += 1
                // hide() doesn't call onComplete: release the guard here.
                selector.hide()
                if recording != nil {
                    // Kept in the gallery, the window stays closed. The stop releases the guard.
                    stopRecording()
                } else {
                    busy = false
                }
                CaptureWindowController.shared.close()
            }
        }
    }

    // MARK: Captures

    func captureFullScreen() {
        guard !busy else { return }
        guard CaptureEngine.ensurePermission() else { return }
        busy = true
        let (wasVisible, excluded) = hideWindow()
        let screen = CaptureEngine.targetScreen()
        Task { await finish(screen: screen, region: nil, excluding: excluded, reopen: wasVisible) }
    }

    func captureRegion() {
        guard !busy else { return }
        // Before the selector, so a region isn't drawn for nothing.
        guard CaptureEngine.ensurePermission() else { return }
        busy = true
        let (wasVisible, excluded) = hideWindow()
        let screen = CaptureEngine.targetScreen()
        selector.onComplete = { [weak self] rect in
            guard let self else { return }
            guard let rect else {
                // Escape or a click without a drag: nothing to add.
                self.busy = false
                if wasVisible { CaptureWindowController.shared.show() }
                return
            }
            Task { await self.finish(screen: screen, region: rect, excluding: excluded, reopen: wasVisible) }
        }
        // 4 × 4 points: small icons are worth capturing, a stray click isn't.
        selector.show(on: screen, minimumSize: CGSize(width: 4, height: 4))
    }

    func openGallery() {
        CaptureWindowController.shared.show()
    }

    // MARK: Development

    /// `--capture-share-test`: when set, a capture's image ends here, never in the
    /// gallery, and the captures window isn't opened on it.
    var demoImageSink: ((CGImage) -> Void)?
    /// `--capture-share-test`: the guard and the selector's overlay.
    var demoBusy: Bool { busy }
    var demoSelectorWindow: NSWindow? { selector.demoWindow }

    /// `--capture-share-test`: closes a selector left open, as Escape would.
    func demoCancelSelection() {
        guard selector.demoWindow != nil else { return }
        selector.hide()
        busy = false
    }

    // MARK: Recording

    /// The shortcut: starts (region selection first) or stops. Ignored while
    /// the recording starts or ends.
    func toggleRecording() {
        switch recorder.state {
        case .idle: startRecording()
        case .recording: stopRecording()
        case .starting, .finishing: return
        }
    }

    /// The menu bar icon, the automatic stop, the switch-off.
    func stopRecording() {
        guard var current = recording, !current.stopping else { return }
        current.stopping = true
        recording = current
        if recorder.state == .starting {
            // Synchronous: a resumption already queued sees it before the state
            // turns to recording. `record` then releases the guard, the file is removed.
            recorder.cancelStart()
            return
        }
        // Every other state ends through `finishRecording`: the guard is
        // released, the movie is added or removed, never left in .recording/.
        Task { await finishRecording(current) }
    }

    private func startRecording() {
        // ⇧⌘5 during the selector, or during an image capture: ignored.
        guard !busy else { return }
        guard CaptureEngine.ensurePermission() else { return }
        busy = true
        let (wasVisible, _) = hideWindow()
        let screen = CaptureEngine.targetScreen()
        let generation = switchOffs
        selector.onComplete = { [weak self] rect in
            guard let self else { return }
            guard let rect else {
                // Escape or a region under 32 × 32 points: nothing to record.
                self.busy = false
                if wasVisible { CaptureWindowController.shared.show() }
                return
            }
            Task { await self.record(screen: screen, region: rect, reopen: wasVisible, generation: generation) }
        }
        // Smaller than 32 × 32 points, a recording is a mistake.
        selector.show(on: screen, minimumSize: CGSize(width: 32, height: 32))
    }

    /// The window was hidden before: no window number to exclude, the recorder
    /// leaves every Multitool window out.
    /// `generation`: the switch-offs counted when the selector opened.
    private func record(screen: NSScreen, region: CGRect, reopen: Bool, generation: Int) async {
        // Switched off between the selection and this task: the switch-off
        // already released the guard, nothing starts.
        guard switchOffs == generation else { return }
        recording = Recording(reopen: reopen, generation: generation)
        do {
            try await recorder.start(screen: screen, region: region,
                                     destination: CaptureStore.shared.newRecordingURL())
        } catch {
            recording = nil
            busy = false
            if case CaptureError.cancelled = error { return }
            Log.screenshot.error("recording failed to start: \(String(describing: error), privacy: .public)")
            NSSound.beep()
            if reopen && switchOffs == generation { CaptureWindowController.shared.show() }
        }
    }

    private func finishRecording(_ current: Recording) async {
        defer {
            recording = nil
            busy = false
        }
        // Switched off during the recording: the movie is kept, the window stays closed.
        var stillOn: Bool { switchOffs == current.generation }
        guard let movie = await recorder.stop() else {
            Log.screenshot.error("recording ended without a usable movie")
            NSSound.beep()
            if current.reopen && stillOn { CaptureWindowController.shared.show() }
            return
        }
        guard let item = await CaptureStore.shared.add(movie: movie) else {
            NSSound.beep()
            if current.reopen && stillOn { CaptureWindowController.shared.show() }
            return
        }
        Log.screenshot.info("recording \(item.pixelWidth)×\(item.pixelHeight) added")
        if stillOn { CaptureWindowController.shared.show(selecting: item.id) }
    }

    /// Orders the window out without closing it, so the Dock icon stays during
    /// a series. Returns whether it was visible and its number, to exclude it.
    private func hideWindow() -> (Bool, [CGWindowID]) {
        let window = CaptureWindowController.shared
        let wasVisible = window.isVisible
        let excluded = window.windowNumber.map { [$0] } ?? []
        if wasVisible { window.hide() }
        return (wasVisible, excluded)
    }

    private func finish(screen: NSScreen, region: CGRect?, excluding: [CGWindowID], reopen: Bool) async {
        defer { busy = false }
        let generation = switchOffs
        // Switched off during the capture or the encoding: the capture is kept,
        // the window stays closed.
        var stillOn: Bool { switchOffs == generation }
        do {
            let image = try await CaptureEngine.capture(screen: screen, region: region, excluding: excluding)
            if let sink = demoImageSink {
                sink(image)
                return
            }
            guard let item = await CaptureStore.shared.add(image: image, scale: Double(screen.backingScaleFactor)) else {
                if reopen && stillOn { CaptureWindowController.shared.show() }
                return
            }
            Log.screenshot.info("capture \(item.pixelWidth)×\(item.pixelHeight) added")
            if stillOn { CaptureWindowController.shared.show(selecting: item.id) }
        } catch {
            Log.screenshot.error("capture failed: \(String(describing: error), privacy: .public)")
            if reopen && stillOn { CaptureWindowController.shared.show() }
        }
    }
}
