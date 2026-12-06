import AppKit
import Combine

/// Wires the screenshot pieces to the settings: the 3 global shortcuts only
/// exist while the module is enabled. Captures stay on disk when it is off.
@MainActor
final class ScreenshotModule {
    static let shared = ScreenshotModule()
    private var cancellables: Set<AnyCancellable> = []
    /// nil until the settings were applied once.
    private var enabled: Bool?
    /// One capture at a time, from the shortcut press to the image in the store.
    private var busy = false
    /// Counts switch-offs: a capture that sees it change mid-way doesn't reopen the window.
    private var switchOffs = 0
    /// Its own selector: Region Share keeps its own state and minimum size.
    private let selector = RegionSelector()

    private enum HotKeyName {
        static let fullScreen = "screenshot.fullScreen"
        static let region = "screenshot.region"
        static let gallery = "screenshot.gallery"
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
                busy = false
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
