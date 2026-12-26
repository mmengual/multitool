import AppKit
import SwiftUI
import Combine
import CoreImage
import CoreMedia
import ScreenCaptureKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var eventTap: EventTap?
    private var windowMover: WindowMover?
    private let popover = NSPopover()
    private var popoverMonitor: Any?
    private var permissionTimer: Timer?
    private var cancellables: Set<AnyCancellable> = []
    /// The 3 sources of the menu bar button, read by `refreshStatusButton`.
    private var droppedKeys = 0
    private var anomalyTitle: String?       // non-nil: the icon is tinted
    private var recordingTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Orbe, theme `sombre`: every window, popover and alert is dark.
        NSApp.appearance = NSAppearance(named: .darkAqua)
        NSApp.mainMenu = MainMenu.make(target: self)
        HangWatchdog.start()
        setUpStatusItem()

        KeyboardSwap.shared.start()
        GameDetector.shared.start()
        ClipboardModule.shared.start()
        ScreenshotModule.shared.start()
        KeepAwake.shared.start()
        HelperClient.shared.refresh()
        UpdateController.shared.start()

        bindModules()
        // Also when the module is off: icons it switched off are switched back on.
        MenuBarVisibility.shared.start()
        startInputModules()
        handleDevArguments()
    }

    // MARK: - Accessibility

    /// The chatter filter and Window Mover need the Accessibility permission. Without
    /// it, macOS shows its own prompt (and lists Multitool in the settings), and
    /// we retry every 2 s: the modules start as soon as the permission is granted,
    /// without relaunching. The clipboard history works in the meantime.
    private func startInputModules() {
        if eventTap == nil {
            let tap = EventTap()
            if tap.start() { eventTap = tap }
        }
        if windowMover == nil {
            let mover = WindowMover()
            if mover.start() { windowMover = mover }
        }

        let ready = eventTap != nil && windowMover != nil
        if ready {
            permissionTimer?.invalidate()
            permissionTimer = nil
            applyChatterState()
            applyWindowMoverState()
            Log.app.info("input modules started")
        } else if permissionTimer == nil {
            Log.app.info("accessibility missing: prompting and waiting")
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard AXIsProcessTrusted() else { return }
                    self?.startInputModules()
                }
            }
        }
    }

    /// Development shortcuts: `--settings <pane>` opens the settings window
    /// on a pane, `--clipboard` opens the history panel, `--popover` the menu bar popover,
    /// `--monitor` and `--monitor-startup` the monitor (on the Démarrage tab for the latter),
    /// `--update-in-background` checks for an update and installs it on quit.
    private func handleDevArguments() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--settings") {
            let pane = args.indices.contains(i + 1) ? SettingsPane(rawValue: args[i + 1]) : nil
            openSettings(pane)
        }
        if args.contains("--clipboard") { ClipboardPanelController.shared.show() }
        // `--captures` opens the captures window, `--capture-full` takes a full screen
        // capture and opens the window on it. Both work with the module off.
        if args.contains("--captures") { CaptureWindowController.shared.show() }
        if args.contains("--capture-full") { ScreenshotModule.shared.captureFullScreen() }
        // `--annotate-demo` adds a plain capture made for the test, annotates it with
        // one shape of each kind and opens the window on it. Delete it afterwards.
        if args.contains("--annotate-demo") { CaptureWindowController.shared.showAnnotationDemo() }
        // `--record-demo <folder> [--record-seconds n]` records the region (100, 100, 640, 400)
        // of the main screen for n seconds (3 by default), over a moving pattern, adds it
        // to the gallery, exports it to <folder> in MP4 and in full width GIF, and opens
        // the window on it. Delete it afterwards.
        if let i = args.firstIndex(of: "--record-demo") {
            let folder = args.indices.contains(i + 1) ? URL(fileURLWithPath: args[i + 1], isDirectory: true) : nil
            let seconds = args.firstIndex(of: "--record-seconds")
                .flatMap { args.indices.contains($0 + 1) ? Double(args[$0 + 1]) : nil } ?? 3
            Task { await RecordDemo.run(seconds: max(1, seconds), exportFolder: folder) }
        }
        // `--share-demo [--share-seconds n] [--share-screen i] [--share-fps n] [--share-max-height n]`
        // shares the record demo's region of the main screen (or of `NSScreen.screens[i]`),
        // over its moving pattern, for n seconds (10 by default), after n seconds at rest.
        // Writes the images received and posted, the CPU time of the share and at rest, and
        // the image size to the log, then parks the scene, reconfigures the stream, checks
        // both, then tucks the scene (see `ShareDemo.tuckSteps`, images to the folder of
        // `--share-images`, the temporary folder by default), with the witness window in the
        // shared region, and ends on a simulated stream error. `--share-fps` and
        // `--share-max-height` stand in for the settings during the run, without writing them.
        // With `--share-apps <bundle id,...> [--share-region x,y,w,h] [--share-images <folder>]`:
        // shares the region (top left points of the screen, the demo's region by default)
        // limited to these apps, writes the image received to <folder>/apps.png, opens a
        // still pattern and writes <folder>/nouvelle-fenetre.png. Then, during the share and
        // through the same path as the pane: the switch off (tout.png), on again
        // (retour.png), on without any app (noir.png), and without the pattern
        // (noir-sans-mire.png). Stops. No rest measure. The updates, the filters posted and
        // the images received around each change are written to the log.
        // With `--share-focus <bundle id,...> [--share-images <folder>]`: a share of these
        // apps followed by focus, without the picker. Writes the image of the starting
        // window to <folder>/depart.png, has the frontmost window of another app of the
        // list posted through the tracker's path, without activating it, writes
        // <folder>/changement.png, then asks for a window of an app outside the list,
        // which must be refused. The stream's state, the images received and the delay of
        // each change are written to the log. Tucks the scene (`ShareDemo.tuckSteps`), stops.
        if args.contains("--share-demo") {
            let seconds = args.firstIndex(of: "--share-seconds")
                .flatMap { args.indices.contains($0 + 1) ? Double(args[$0 + 1]) : nil } ?? 10
            let screen = args.firstIndex(of: "--share-screen")
                .flatMap { args.indices.contains($0 + 1) ? Int(args[$0 + 1]) : nil } ?? 0
            let settings = Settings.shared
            let fps = args.firstIndex(of: "--share-fps")
                .flatMap { args.indices.contains($0 + 1) ? Int(args[$0 + 1]) : nil } ?? settings.regionShareFPS
            let maxHeight = args.firstIndex(of: "--share-max-height")
                .flatMap { args.indices.contains($0 + 1) ? Int(args[$0 + 1]) : nil } ?? settings.regionShareMaxHeight
            let apps = args.firstIndex(of: "--share-apps")
                .flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
                .map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
            let region = args.firstIndex(of: "--share-region")
                .flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
                .flatMap { text -> CGRect? in
                    let v = text.split(separator: ",").compactMap { Double($0) }
                    return v.count == 4 ? CGRect(x: v[0], y: v[1], width: v[2], height: v[3]) : nil
                } ?? RecordDemo.region
            let images = args.firstIndex(of: "--share-images")
                .flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
                .map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            let focusApps = args.firstIndex(of: "--share-focus")
                .flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
                .map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
            Task {
                if let focusApps {
                    let closeTest = args.firstIndex(of: "--share-close-test")
                        .flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
                        .map { $0.split(separator: ",").map { URL(fileURLWithPath: String($0)) } } ?? []
                    await ShareDemo.runFocus(focusApps, screenIndex: screen, fps: max(1, fps),
                                             maxHeight: max(0, maxHeight), folder: images, closeTest: closeTest)
                } else if let apps {
                    await ShareDemo.runApps(apps, region: region, screenIndex: screen, fps: max(1, fps),
                                            maxHeight: max(0, maxHeight), folder: images)
                } else {
                    await ShareDemo.run(seconds: max(1, seconds), screenIndex: screen, fps: max(1, fps),
                                        maxHeight: max(0, maxHeight), folder: images)
                }
            }
        }
        // `--capture-share-test <folder> [--share-focus <bundle id,...>] [--steal-activation]`:
        // a region capture through the shortcut's path, without a share, then during a share
        // of the demo's region, then during a share of these apps. Each time, the app's
        // activation, the key window, the selector's rank in the window list and the guard
        // are written to the log, then a single synthetic drag is posted on the selector and
        // the pointer put back. With `--steal-activation`, a 2nd process of this binary takes
        // the activation once the selector is shown, before the drag, as another app or a
        // popover handing the activation back does. The image goes to <folder>, never to
        // the gallery.
        if let i = args.firstIndex(of: "--capture-share-test"), args.indices.contains(i + 1) {
            let folder = URL(fileURLWithPath: args[i + 1], isDirectory: true)
            let focusApps = args.firstIndex(of: "--share-focus")
                .flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
                .map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
            let steal = args.contains("--steal-activation")
            Task { await CaptureShareTest.run(folder: folder, focusApps: focusApps, stealActivation: steal) }
        }
        // `--montage-demo <folder> [--record-seconds n]` checks the montage timeline on
        // fixed cases, records like `--record-demo`, edits the recording (trims of 0.5 s,
        // a cut of 1 s in the middle, speed 2), waits for its render, exports the edited
        // MP4 and its GIF at 10 and 25 images per second to <folder>, resets the montage,
        // exports the MP4 again, edits it once more, opens the window on it and runs the
        // montage editor there (speed, undo, redo, a passage removed and restored, a refused
        // montage). With `--snapshot`, the snapshot waits for the render and the band.
        // Every check is written to the log. Delete the capture afterwards.
        let snapshotPath = args.firstIndex(of: "--snapshot")
            .flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
        let montageDemo = args.firstIndex(of: "--montage-demo").flatMap { args.indices.contains($0 + 1) ? $0 : nil }
        if let i = montageDemo {
            let folder = URL(fileURLWithPath: args[i + 1], isDirectory: true)
            let seconds = args.firstIndex(of: "--record-seconds")
                .flatMap { args.indices.contains($0 + 1) ? Double(args[$0 + 1]) : nil } ?? 3
            Task { await MontageDemo.run(seconds: max(3, seconds), exportFolder: folder, snapshot: snapshotPath) }
        }
        // `--keep-awake-demo`: the Anti-veille module over simulated power sources, each
        // step checked and written to the log.
        if args.contains("--keep-awake-demo") { KeepAwake.shared.runDemo() }
        if args.contains("--monitor") { MonitorWindowController.shared.show() }
        // `--monitor-startup`: same, on the Démarrage tab.
        if args.contains("--monitor-startup") {
            UserDefaults.standard.set(MonitorTab.startup.rawValue, forKey: MonitorTab.storageKey)
            MonitorWindowController.shared.show()
        }
        // `--stress-resize`: resizes the frontmost window 10 times a second for 30 s,
        // to reproduce layout freezes.
        if args.contains("--stress-resize") {
            var step = 0
            Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { timer in
                step += 1
                guard step < 300, let window = NSApp.windows.first(where: { $0.isVisible && $0.level == .normal })
                else { timer.invalidate(); return }
                var frame = window.frame
                frame.size.width = 860 + CGFloat((step * 37) % 500)
                frame.size.height = 580 + CGFloat((step * 23) % 300)
                window.setFrame(frame, display: true)
            }
        }
        // `--snapshot <file.png>`: after 12 s, draws the frontmost window into a PNG
        // (no Screen Recording permission needed, it is our own window). With
        // `--montage-demo`, once its window shows the edited animation instead.
        if let path = snapshotPath, montageDemo == nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { WindowSnapshot.write(to: path) }
        }
        if args.contains("--update-in-background") { UpdateController.shared.checkInBackground() }
        if args.contains("--popover") {
            // The status item needs a run loop pass to get its place in the menu bar.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                if let button = self?.statusItem.button { self?.showPopover(from: button) }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        ClipboardModule.shared.stop()
        // Before the module saves the index: a text being typed and the pending renders are written.
        CaptureWindowController.prepareForQuit()
        ScreenshotModule.shared.stop()
    }

    // MARK: - Modules

    private func bindModules() {
        let settings = Settings.shared

        ChatterDetector.shared.$totalDropped
            .receive(on: DispatchQueue.main)
            .sink { [weak self] count in
                self?.droppedKeys = count
                self?.refreshStatusButton()
            }
            .store(in: &cancellables)

        settings.$monitorEnabled
            .receive(on: DispatchQueue.main)
            .sink { enabled in ResourceMonitor.shared.setBackgroundEnabled(enabled) }
            .store(in: &cancellables)

        // An anomaly tints the menu bar icon, without any notification.
        ResourceMonitor.shared.$anomalies
            .combineLatest(settings.$monitorEnabled)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] anomalies, enabled in
                let flagged = enabled && anomalies.contains { $0.severity != .info }
                self?.anomalyTitle = flagged ? (anomalies.first?.title ?? "Multitool") : nil
                self?.refreshStatusButton()
            }
            .store(in: &cancellables)

        KeepAwake.shared.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshStatusButton() }
            .store(in: &cancellables)

        // A recording takes over the button: a red stop icon and the time elapsed.
        CaptureRecorder.shared.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in self?.recordingChanged(state) }
            .store(in: &cancellables)

        settings.$enabled
            .combineLatest(settings.$pauseInGame, GameDetector.shared.$inGame)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _, _ in DispatchQueue.main.async { self?.applyChatterState() } }
            .store(in: &cancellables)

        settings.$windowMoverEnabled
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.applyWindowMoverState() } }
            .store(in: &cancellables)

        // The chevron doesn't need the Accessibility permission, only its click does.
        settings.$menuBarEnabled
            .receive(on: DispatchQueue.main)
            .sink { enabled in enabled ? MenuBarChevron.shared.start() : MenuBarChevron.shared.stop() }
            .store(in: &cancellables)
    }

    // Published values are read after the change lands (hence the async hop above).

    private func applyChatterState() {
        let s = Settings.shared
        let inGame = GameDetector.shared.inGame
        let active = s.enabled && !(s.pauseInGame && inGame)
        Log.app.info("chatter filter enabled=\(s.enabled) pauseInGame=\(s.pauseInGame) inGame=\(inGame) -> active=\(active)")
        active ? eventTap?.enable() : eventTap?.disable()
    }

    private func applyWindowMoverState() {
        Settings.shared.windowMoverEnabled ? windowMover?.enable() : windowMover?.disable()
    }

    // MARK: - Status item and popover

    private func recordingChanged(_ state: CaptureRecorder.State) {
        if case .recording = state {
            if recordingTimer == nil {
                let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                    Task { @MainActor in self?.refreshStatusButton() }
                }
                // Common modes: the time keeps running while a menu is open.
                RunLoop.main.add(timer, forMode: .common)
                recordingTimer = timer
            }
        } else {
            recordingTimer?.invalidate()
            recordingTimer = nil
        }
        // The published value lands after the sink: read it on the next pass.
        DispatchQueue.main.async { [weak self] in self?.refreshStatusButton() }
    }

    /// The one place that decides what the button shows, from the recording,
    /// the dropped keys, the anomalies and the keep awake module.
    ///
    /// Never sets `contentTintColor`: on macOS 27's menu bar, tinting an
    /// `NSStatusBarButton` turns both its template icon and its title pure black.
    /// Colored states apply a palette symbol configuration (`isTemplate` becomes
    /// `false`), while the normal state stays a template image.
    private func refreshStatusButton() {
        guard let button = statusItem?.button else { return }
        button.contentTintColor = nil
        if case .recording(let since) = CaptureRecorder.shared.state {
            button.image = Self.statusSymbol("stop.circle.fill",
                                             description: "Arrêter l'enregistrement",
                                             palette: [.white, .systemRed])
            let seconds = max(0, Int(Date().timeIntervalSince(since)))
            button.title = String(format: " %d:%02d", seconds / 60, seconds % 60)
            button.toolTip = "Arrêter l'enregistrement"
        } else {
            let palette: [NSColor]? = anomalyTitle != nil ? [NSColor(Orbe.alerte)] : nil
            // Filled while the Mac is kept awake.
            let awake = KeepAwake.shared.state == .active
            button.image = Self.statusSymbol(awake ? "wrench.and.screwdriver.fill" : "wrench.and.screwdriver",
                                             description: awake ? "Multitool, anti-veille active" : "Multitool",
                                             palette: palette)
            button.title = droppedKeys > 0 ? " \(droppedKeys)" : ""
            button.toolTip = anomalyTitle ?? (awake ? "Multitool, anti-veille active" : "Multitool")
        }
    }

    private static func statusSymbol(_ name: String, description: String, palette: [NSColor]?) -> NSImage? {
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: description) else { return nil }
        guard let palette else { return base }
        return base.withSymbolConfiguration(.init(paletteColors: palette)) ?? base
    }

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "wrench.and.screwdriver",
                                   accessibilityDescription: "Multitool")
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        popover.behavior = .transient
        popover.animates = true
        let host = NSHostingController(rootView: PopoverView { [weak self] pane in
            self?.openSettings(pane)
        })
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
    }

    @objc private func togglePopover(_ sender: NSStatusBarButton) {
        // During a recording, the icon is its stop button.
        if case .recording = CaptureRecorder.shared.state {
            ScreenshotModule.shared.stopRecording()
            return
        }
        popover.isShown ? closePopover() : showPopover(from: sender)
    }

    private func showPopover(from button: NSStatusBarButton) {
        presentPopover(relativeTo: button.bounds, of: button)
    }

    private func presentPopover(relativeTo rect: NSRect, of view: NSView) {
        popover.show(relativeTo: rect, of: view, preferredEdge: .minY)
        // An .accessory app doesn't take focus on its own: bring it forward
        // so the SwiftUI controls get their events.
        NSApp.activate(ignoringOtherApps: true)
        popover.contentViewController?.view.window?.makeKey()
        // No focus ring on the first control: the popover is used with the mouse.
        popover.contentViewController?.view.window?.makeFirstResponder(nil)
        popoverMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.closePopover() }
        }
    }

    private func closePopover() {
        popover.performClose(nil)
        if let monitor = popoverMonitor {
            NSEvent.removeMonitor(monitor)
            popoverMonitor = nil
        }
    }

    // MARK: - Settings

    @objc func openSettingsFromMenu(_ sender: Any?) { openSettings(nil) }
    @objc func checkForUpdatesFromMenu(_ sender: Any?) { UpdateController.shared.checkForUpdates() }

    func openSettings(_ pane: SettingsPane?) {
        closePopover()
        SettingsWindowController.shared.show(pane)
    }
}

/// `--record-demo`: a recording made for the test, never one of the user's.
/// A Multitool window with a moving pattern covers the region and is kept in
/// the image, so the movie has real, different frames. `--record-still`
/// freezes the pattern: the screen doesn't change, the movie must last anyway.
@MainActor
enum RecordDemo {
    /// Display-local top-left points of the main screen.
    static let region = CGRect(x: 100, y: 100, width: 640, height: 400)

    static func run(seconds: Double, exportFolder: URL?) async {
        guard let item = await record(seconds: seconds, exportFolder: exportFolder) else { return }
        if let exportFolder { await export(item, movie: CaptureStore.shared.fileURL(for: item), to: exportFolder) }
        CaptureWindowController.shared.show(selecting: item.id)
    }

    /// Records the region over the pattern and adds the movie to the gallery.
    static func record(seconds: Double, exportFolder: URL?) async -> CaptureItem? {
        // Never asks: the permission is the user's to give.
        guard CGPreflightScreenCaptureAccess() else {
            Log.screenshot.error("record demo: Screen Recording permission missing")
            return nil
        }
        guard let screen = NSScreen.screens.first else { return nil }
        let still = CommandLine.arguments.contains("--record-still")
        let pattern = PatternWindow(region: region, screen: screen, moving: !still)
        pattern.orderFrontRegardless()
        // ScreenCaptureKit lists a new window after a pass of the window server.
        try? await Task.sleep(nanoseconds: 500_000_000)
        let keeping = pattern.windowNumber > 0 ? [CGWindowID(pattern.windowNumber)] : []
        let recorder = CaptureRecorder.shared
        let store = CaptureStore.shared
        do {
            try await recorder.start(screen: screen, region: region, destination: store.newRecordingURL(),
                                     keeping: keeping)
        } catch {
            Log.screenshot.error("record demo: start failed: \(String(describing: error), privacy: .public)")
            pattern.close()
            return nil
        }
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        let movie = await recorder.stop()
        pattern.close()
        guard let movie, let item = await store.add(movie: movie) else {
            Log.screenshot.error("record demo: no movie added")
            return nil
        }
        let file = store.fileURL(for: item)
        let info = await MovieInfo.read(file)
        let thumbnail = FileManager.default.fileExists(atPath: store.thumbnailURL(for: item).path)
        Log.screenshot.info("""
            record demo: capture \(item.id.uuidString, privacy: .public), \
            file \(info?.pixelWidth ?? 0)×\(info?.pixelHeight ?? 0) px, \(info?.duration ?? 0) s \
            for \(seconds) s asked, still=\(still), thumbnail=\(thumbnail), \
            export folder \(exportFolder?.path ?? "none", privacy: .public)
            """)
        return item
    }

    /// The MP4 copy, then the GIF at the largest width within the pixel budget:
    /// estimated weight, real weight, peak memory.
    private static func export(_ item: CaptureItem, movie: URL, to folder: URL) async {
        let fm = FileManager.default
        let base = (item.fileName as NSString).deletingPathExtension
        let mp4 = folder.appendingPathComponent(base + ".mp4")
        let gif = folder.appendingPathComponent(base + ".gif")
        let duration = item.duration ?? 0
        let fraction = AnimationExporter.gifWidthFractions.first {
            AnimationExporter.gifFitsBudget(pixelWidth: item.pixelWidth, pixelHeight: item.pixelHeight,
                                            scale: item.scale, duration: duration,
                                            options: GIFOptions(widthFraction: $0))
        }
        let options = GIFOptions(widthFraction: fraction ?? 1)
        func size(_ url: URL) -> Int64 {
            (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        }
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try AnimationExporter.copyMovie(movie, to: mp4)
            guard fraction != nil else {
                Log.screenshot.info("record demo: exported MP4 \(size(mp4)) bytes, no GIF width within the budget")
                return
            }
            let peakBefore = peakMemory()
            var start = Date()
            let estimate = try await AnimationExporter.estimateGIFBytes(movie: movie, montage: AnimationMontage(),
                                                                        scale: item.scale, options: options)
            let estimateSeconds = Date().timeIntervalSince(start)
            start = Date()
            try await AnimationExporter.writeGIF(movie: movie, montage: AnimationMontage(), scale: item.scale,
                                                 options: options, to: gif) { _ in }
            let gifSeconds = Date().timeIntervalSince(start)
            let actual = size(gif)
            let pixels = AnimationExporter.gifPixelSize(pixelWidth: item.pixelWidth, pixelHeight: item.pixelHeight,
                                                        scale: item.scale, options: options)
            let images = AnimationExporter.gifFrameCount(duration: duration, frameStep: options.frameStep)
            let gap = actual > 0 ? Double(estimate - actual) / Double(actual) * 100 : 0
            Log.screenshot.info("""
                record demo: exported MP4 \(size(mp4)) bytes, GIF at \(Int((options.widthFraction * 100).rounded())) % \
                of the width, \(Int(pixels.width))×\(Int(pixels.height)) px, \
                \(images) images expected, estimated \(estimate) bytes in \(estimateSeconds) s, \
                actual \(actual) bytes in \(gifSeconds) s, gap \(gap) %, \
                peak memory \(peakBefore) bytes before the GIF, \(peakMemory()) bytes after
                """)
        } catch {
            Log.screenshot.error("record demo: export failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// `ru_maxrss`: the peak resident size of the process, in bytes on macOS.
    static func peakMemory() -> Int {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return usage.ru_maxrss
    }

    /// A small borderless window over the region: a block of color crossing it.
    fileprivate final class PatternWindow: NSWindow {
        private var timer: Timer?

        init(region: CGRect, screen: NSScreen, moving: Bool) {
            let frame = CGRect(x: screen.frame.minX + region.minX, y: screen.frame.maxY - region.maxY,
                               width: region.width, height: region.height)
            super.init(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            isReleasedWhenClosed = false
            level = .floating
            hasShadow = false
            let view = PatternView(frame: NSRect(origin: .zero, size: frame.size))
            contentView = view
            guard moving else { return }
            let start = Date()
            let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak view] _ in
                Task { @MainActor in
                    view?.phase = Date().timeIntervalSince(start)
                    view?.needsDisplay = true
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        override func close() {
            timer?.invalidate()
            timer = nil
            super.close()
        }
    }

    private final class PatternView: NSView {
        var phase: TimeInterval = 0

        override func draw(_ dirtyRect: NSRect) {
            NSColor.white.setFill()
            bounds.fill()
            let side: CGFloat = 80
            // Back and forth across the width in 2 seconds, the color turning with it.
            let travel = bounds.width - side
            let t = phase.truncatingRemainder(dividingBy: 2) / 2
            let x = travel * CGFloat(t < 0.5 ? t * 2 : 2 - t * 2)
            NSColor(hue: CGFloat(phase.truncatingRemainder(dividingBy: 4) / 4), saturation: 0.8,
                    brightness: 0.9, alpha: 1).setFill()
            NSRect(x: x, y: (bounds.height - side) / 2, width: side, height: side).fill()
        }
    }
}

/// `--share-demo`: a share of the record demo's region, over its moving pattern,
/// kept in the image. The CPU time is measured over the share only, without the launch.
/// After the measure, the scene is parked and the stream reconfigured, each step checked.
@MainActor
enum ShareDemo {
    /// `screenIndex`: in `NSScreen.screens`, 0 = the main screen.
    static func run(seconds: Double, screenIndex: Int, fps: Int, maxHeight: Int, folder: URL) async {
        // Never asks: the permission is the user's to give.
        guard CGPreflightScreenCaptureAccess() else {
            Log.app.error("share demo: Screen Recording permission missing")
            return
        }
        guard NSScreen.screens.indices.contains(screenIndex) else {
            Log.app.error("share demo: no screen \(screenIndex)")
            return
        }
        let screen = NSScreen.screens[screenIndex]
        geometryChecks(screen: screen)
        let pattern = RecordDemo.PatternWindow(region: RecordDemo.region, screen: screen, moving: true)
        pattern.orderFrontRegardless()
        // The launch settles, then the app at rest over the pattern is measured for the
        // same duration: the share's own cost is the difference.
        try? await Task.sleep(nanoseconds: 10_000_000_000)
        let restBefore = cpuSeconds()
        let restStart = Date()
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        let rest = cpuSeconds() - restBefore
        let restElapsed = Date().timeIntervalSince(restStart)
        let keeping = pattern.windowNumber > 0 ? [CGWindowID(pattern.windowNumber)] : []
        let share = RegionShareController.shared
        await share.startDemo(region: RecordDemo.region, screen: screen, fps: fps, maxHeight: maxHeight,
                              keeping: keeping)
        guard case .sharing = share.state else {
            Log.app.error("share demo: share not started: \(String(describing: share.state), privacy: .public)")
            pattern.close()
            return
        }
        // The window server shows a moved or opened window after a short while.
        try? await Task.sleep(nanoseconds: 500_000_000)
        logScene("in front", share)
        let cpuBefore = cpuSeconds()
        let countsBefore = share.demoCounts
        let start = Date()
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        let elapsed = Date().timeIntervalSince(start)
        let cpu = cpuSeconds() - cpuBefore
        let counts = share.demoCounts
        let received = counts.received - countsBefore.received
        let posted = counts.posted - countsBefore.posted
        // Notice: kept in the log store, readable after the run with `log show`.
        Log.app.notice("""
            share demo: \(elapsed, format: .fixed(precision: 2)) s, \
            \(received) images received, \(posted) posted, \
            CPU \(cpu, format: .fixed(precision: 3)) s user+system \
            (\(cpu / elapsed * 100, format: .fixed(precision: 1)) % of a core), \
            at rest before \(rest, format: .fixed(precision: 3)) s \
            (\(rest / restElapsed * 100, format: .fixed(precision: 1)) %), \
            image \(Int(counts.imageSize.width))×\(Int(counts.imageSize.height)) px, \
            \(share.demoSettings, privacy: .public)
            """)

        // Parked: the images keep coming.
        share.parkScene()
        let beforeParked = share.demoCounts.posted
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        logScene("parked, \(share.demoCounts.posted - beforeParked) images posted in 2 s", share)
        // Reconfigured to 200 px high at 30 images/s: the image and the scene follow.
        await share.demoReconfigure(fps: 30, maxHeight: 200)
        let beforeReconfigured = share.demoCounts.posted
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        let size = share.demoCounts.imageSize
        logScene("""
            reconfigured to 200 px at 30 images/s, \(share.demoCounts.posted - beforeReconfigured) images \
            posted in 2 s, image \(Int(size.width))×\(Int(size.height)) px
            """, share)
        share.showScene()
        try? await Task.sleep(nanoseconds: 500_000_000)
        logScene("shown again", share)

        // Lot 4: tucked, resized while tucked, the witness in the region, then an error.
        share.tuckScene()
        try? await Task.sleep(nanoseconds: 500_000_000)
        let frameBefore = sceneBounds(share)
        let witnessBefore = share.demoWitness?.frame.size ?? .zero
        await share.demoReconfigure(fps: fps, maxHeight: maxHeight)
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        let resized = share.demoCounts.imageSize
        Log.app.notice("""
            share demo: tuck: resized while tucked to \(Int(resized.width))×\(Int(resized.height)) px: scene \
            \(frameBefore, privacy: .public) then \(sceneBounds(share), privacy: .public), \(sceneRank(share), privacy: .public), \
            place \(String(describing: share.scenePlace), privacy: .public), witness \(Int(witnessBefore.width))×\(Int(witnessBefore.height)) \
            then \(Int(share.demoWitness?.frame.width ?? 0))×\(Int(share.demoWitness?.frame.height ?? 0)) points
            """)
        await tuckSteps(share, folder: folder, witnessOver: pattern)
        await share.stop()
        pattern.close()
    }

    /// Lot 4, `--share-focus` with a test app: the test app relaunched without activation
    /// and added to the list, its window shown (`retrait-avant.png`), the app removed by
    /// `updateFocusApps` (`retrait-apres.png`, delay, stream), a window of it asked then
    /// refused. Then 4 removals each followed by a competing request: its app's signal at
    /// once, its window asked at once, a restart of the stream running, an update of its
    /// 2nd window being posted. Each time, the windows of the test app posted after the
    /// removal and the one shown 1.5 s later are written to the log: the test app must
    /// leave the image and never come back. The test app quits at the end.
    static func removalSteps(_ share: RegionShareController, testApp: String, url: URL, folder: URL) async {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        guard let running = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration) else {
            Log.app.error("share demo: removal: test app not launched")
            return
        }
        let pid = running.processIdentifier
        var windows: [CGWindowID] = []
        for _ in 0..<50 where windows.count < 2 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            windows = windowsOf(pid)
        }
        guard let first = windows.first else {
            Log.app.error("share demo: removal: test app without a window")
            return
        }
        let second = windows.dropFirst().first
        guard case .focus(let initial) = share.source else { return }
        let without = initial.subtracting([testApp])
        let with = without.union([testApp])

        /// Waits for the focus passes to settle: no pass for 400 ms, 3 s at most.
        func settle() async {
            let deadline = Date().addingTimeInterval(3)
            var passes = share.demoFocusPasses
            var still = Date()
            while Date() < deadline, Date().timeIntervalSince(still) < 0.4 {
                try? await Task.sleep(nanoseconds: 20_000_000)
                if share.demoFocusPasses != passes { passes = share.demoFocusPasses; still = Date() }
            }
        }
        /// The test app in the list and its window shown.
        func showTestApp(_ window: CGWindowID) async -> Bool {
            if case .focus(let apps) = share.source, !apps.contains(testApp) { share.updateFocusApps(with) }
            await settle()
            share.requestFocus(.window(window))
            await settle()
            return share.demoFocusShown == window
        }
        /// After a removal at `removed`: the test app's windows posted since, and when the
        /// image left it.
        // The images posted on the scene and the witness, as they show them: the test app's
        // windows are plain blue or green, the black image is all zero.
        let shown = ShownImages()
        let subscription = share.framePublisher.sink { buffer in
            let kind = imageKind(buffer)
            MainActor.assumeIsolated { shown.images.append((Date(), kind)) }
        }
        defer { subscription.cancel() }
        func outcome(since removed: Date) -> String {
            let images = shown.images.filter { $0.at >= removed }
            let lastTest = shown.images.last { $0.at < removed }?.kind == "test app"
            let firstOther = images.first { $0.kind != "test app" }.map { $0.at.timeIntervalSince(removed) * 1000 }
            let testAfter = images.filter { $0.kind == "test app" }
            let back = firstOther.map { f in testAfter.contains { $0.at.timeIntervalSince(removed) * 1000 > f } } ?? false
            let kinds = images.prefix(4).map { String(format: "%@ +%.0f", $0.kind, $0.at.timeIntervalSince(removed) * 1000) }
            let imageLine = "images posted: last before the removal \(lastTest ? "of the test app" : "not of the test app"), "
                + "first other image \(firstOther.map { String(format: "+%.0f ms", $0) } ?? "NONE"), "
                + "test app images after it \(back ? "YES" : "none"), \(testAfter.count) test app image(s) after the removal, "
                + "first images [\(kinds.joined(separator: ", "))]"
            return filterOutcome(since: removed) + ". " + imageLine
        }
        func filterOutcome(since removed: Date) -> String {
            let after = share.demoShownHistory.filter { $0.at >= removed }
            let left = after.first { $0.pid != pid }.map { $0.at.timeIntervalSince(removed) * 1000 }
            let testPosts = after.filter { $0.pid == pid }.map {
                String(format: "%@ at +%.0f ms", "\($0.window ?? 0)", $0.at.timeIntervalSince(removed) * 1000)
            }
            let backAfterLeaving = left.map { l in after.contains { $0.pid == pid && $0.at.timeIntervalSince(removed) * 1000 > l } } ?? false
            return "filter left the test app \(left.map { String(format: "%.0f ms", $0) } ?? "NEVER") after the removal, "
                + "test app windows posted after the removal: \(testPosts.isEmpty ? "none" : testPosts.joined(separator: ", ")), "
                + "back after leaving \(backAfterLeaving ? "YES" : "no"), shown now \(describe(share.demoFocusShown)), "
                + "test app shown now \(share.demoFocusShown.flatMap(ownerPID) == pid ? "YES" : "no")"
        }

        // The simple removal, with the images.
        guard await showTestApp(first) else {
            Log.app.error("share demo: removal: test app window not shown: \(describe(share.demoFocusShown), privacy: .public)")
            return
        }
        await writeScene(share, to: folder.appendingPathComponent("retrait-avant.png"), step: "removal: before")
        let stream = share.demoStream
        let received = share.demoCounts.received
        var states = Set<String>()
        let removed = Date()
        share.updateFocusApps(without)
        while share.demoFocusShown.flatMap(ownerPID) == pid, Date().timeIntervalSince(removed) < 3 {
            states.insert(String(describing: share.state))
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        states.insert(String(describing: share.state))
        await writeScene(share, to: folder.appendingPathComponent("retrait-apres.png"), step: "removal: after")
        Log.app.notice("""
            share demo: removal: \(outcome(since: removed), privacy: .public), states \(states.sorted().joined(separator: "/"), privacy: .public), \
            same stream \(share.demoStream != nil && share.demoStream == stream), \(share.demoCounts.received - received) images received, \
            last pass \(share.demoFocusLog, privacy: .public)
            """)
        // The picker of « Apps » drawn off screen, the apps of the share checked.
        if case .focus(let current) = share.source {
            let pickerApps = RegionShareApps.withWindows()
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            // As `AppPicker.show(mode: .edit)`: a chosen app without a tile is not counted.
            let checked = current.intersection(pickerApps.map(\.bundleID))
            let renderer = ImageRenderer(content: AppPickerView(model: AppPickerModel(apps: pickerApps, checked: checked),
                                                                editing: true, onCancel: {}, onShare: { _ in },
                                                                scrolls: false))
            renderer.scale = 2
            if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: folder.appendingPathComponent("choix-des-apps-edition.png"))
            }
        }
        let passes = share.demoFocusPasses
        let asked = Date()
        share.requestFocus(.window(first))
        await settle()
        Log.app.notice("share demo: removal: window \(first) of the removed app asked: \(share.demoFocusPasses - passes) pass(es), \(share.demoFocusShown == first ? "POSTED" : "refused", privacy: .public), \(outcome(since: asked), privacy: .public)")

        // A competing request within 100 ms of the removal.
        let competitors: [(String, () -> Void)] = [
            ("signal of the removed app", { share.requestFocus(.app(pid)) }),
            ("window of the removed app asked", { share.requestFocus(.window(first)) }),
            ("stream restart running", { Task { await share.demoRestartFocusStream() } }),
        ]
        for (name, competitor) in competitors {
            guard await showTestApp(first) else {
                Log.app.error("share demo: removal, \(name, privacy: .public): test app window not shown")
                continue
            }
            let restarts = share.demoFocusRestarts
            let removed = Date()
            if name.hasPrefix("stream restart") {
                // The restart first, the removal while it runs.
                competitor()
                try? await Task.sleep(nanoseconds: 10_000_000)
                share.updateFocusApps(without)
            } else {
                share.updateFocusApps(without)
                try? await Task.sleep(nanoseconds: 30_000_000)
                competitor()
            }
            await settle()
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            Log.app.notice("share demo: removal, \(name, privacy: .public): \(outcome(since: removed), privacy: .public), state \(String(describing: share.state), privacy: .public), \(share.demoFocusRestarts - restarts) restart(s)")
        }
        // An update of the test app's 2nd window being posted when the removal comes.
        if let second, await showTestApp(first) {
            let removed: Date
            let passes = share.demoFocusPasses
            share.requestFocus(.window(second))
            // Past the 100 ms of grouping: the update reads the content or posts the filter.
            try? await Task.sleep(nanoseconds: 140_000_000)
            let running = share.demoFocusPasses == passes
            removed = Date()
            share.updateFocusApps(without)
            await settle()
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            Log.app.notice("share demo: removal, update of the 2nd window running (\(running ? "still running" : "ALREADY ENDED", privacy: .public) at the removal): \(outcome(since: removed), privacy: .public), state \(String(describing: share.state), privacy: .public)")
        }
        DistributedNotificationCenter.default().postNotificationName(.init("\(testApp).quit"), object: nil,
                                                                     deliverImmediately: true)
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        Log.app.notice("share demo: removal: test app quit, state \(String(describing: share.state), privacy: .public), shown \(describe(share.demoFocusShown), privacy: .public)")
    }

    @MainActor
    private final class ShownImages {
        var images: [(at: Date, kind: String)] = []
    }

    /// `test app` for the plain blue or green of the test app's windows, `black` for the
    /// black image, `other` otherwise. Read at 3/4 of the content's width and height, below
    /// the title bar and the label.
    nonisolated static func imageKind(_ buffer: CMSampleBuffer) -> String {
        guard let pixels = CMSampleBufferGetImageBuffer(buffer) else { return "none" }
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        let content = ShareWindowController.contentPixels(of: buffer) ?? CGRect(x: 0, y: 0, width: width, height: height)
        let x = min(width - 1, max(0, Int(content.minX + content.width * 0.75)))
        let y = min(height - 1, max(0, Int(content.minY + content.height * 0.75)))
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixels) else { return "none" }
        let p = base.advanced(by: y * CVPixelBufferGetBytesPerRow(pixels) + x * 4).assumingMemoryBound(to: UInt8.self)
        let (b, g, r, a) = (Double(p[0]) / 255, Double(p[1]) / 255, Double(p[2]) / 255, Double(p[3]) / 255)
        if a == 0 || r + g + b < 0.03 { return "black" }
        if b > 0.8, r < 0.45, g < 0.7 { return "test app" }
        if g > 0.6, r < 0.5, b < 0.5 { return "test app" }
        return "other"
    }

    /// The windows of a process on screen, normal level, front to back.
    private static func windowsOf(_ pid: pid_t) -> [CGWindowID] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[CFString: Any]] ?? []
        return list.compactMap { info in
            guard (info[kCGWindowLayer] as? Int) == 0, (info[kCGWindowOwnerPID] as? pid_t) == pid else { return nil }
            return (info[kCGWindowNumber] as? NSNumber)?.uint32Value
        }
    }

    /// Lot 4, the scene tucked: the place changes and their witness window, a window of the
    /// demo over the scene, the scene captured alone (`reduite-recouverte.png`), the witness
    /// (`temoin.png`, made capturable for the shot), the screen under the witness
    /// (`ecran-sous-temoin.png`, the witness must be absent), the scene's rank in the window
    /// list around Multitool's activation, sampled every millisecond. `witnessOver`: the
    /// pattern of a region share, the witness moved over it, the scene captured
    /// (`zone-avec-temoin.png`), then once more with the witness capturable
    /// (`zone-avec-temoin-capturable.png`): the filter alone keeps it out. Without it: the
    /// share stops with the witness open. With it: a stream error ends the share.
    static func tuckSteps(_ share: RegionShareController, folder: URL, witnessOver pattern: NSWindow?) async {
        func witnessState() -> String {
            guard let witness = share.demoWitness else { return "witness none" }
            return "witness \(witness.windowNumber) \(Int(witness.frame.minX)),\(Int(witness.frame.minY)) "
                + "\(Int(witness.frame.width))×\(Int(witness.frame.height)) on screen \(isOnScreen(witness.windowNumber))"
        }
        func place(_ step: String) {
            Log.app.notice("""
                share demo: tuck: \(step, privacy: .public): place \(String(describing: share.scenePlace), privacy: .public), \
                scene \(sceneBounds(share), privacy: .public), \(sceneRank(share), privacy: .public), \(witnessState(), privacy: .public)
                """)
        }
        share.tuckScene()
        try? await Task.sleep(nanoseconds: 700_000_000)
        place("tucked")
        // The place rule, without writing the setting: a kept place, one on no screen.
        if let witness = share.demoWitness {
            let size = witness.frame.size
            let kept = WitnessWindow.origin(size: size, screen: witness.screen, kept: CGPoint(x: 300, y: 300))
            let lost = WitnessWindow.origin(size: size, screen: witness.screen, kept: CGPoint(x: -50_000, y: 0))
            Log.app.notice("share demo: tuck: witness place kept at 300,300 gives \(Int(kept.x)),\(Int(kept.y)), kept at -50000,0 gives \(Int(lost.x)),\(Int(lost.y))")
        }

        // A window of the demo over the scene, as another app's would be.
        guard let sceneFrame = share.sceneFrame else { return }
        let cover = NSWindow(contentRect: sceneFrame.insetBy(dx: -20, dy: -20), styleMask: .borderless,
                             backing: .buffered, defer: false)
        cover.isReleasedWhenClosed = false
        cover.backgroundColor = .systemTeal
        cover.orderFrontRegardless()
        defer { cover.close() }
        try? await Task.sleep(nanoseconds: 700_000_000)
        let coverRank = rank(of: cover.windowNumber)
        Log.app.notice("share demo: tuck: covered by window \(cover.windowNumber) at rank \(coverRank.map(String.init) ?? "-", privacy: .public), \(sceneRank(share), privacy: .public)")
        let received = share.demoCounts.received
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        Log.app.notice("share demo: tuck: covered, \(share.demoCounts.received - received) images received in 1 s")
        await writeScene(share, to: folder.appendingPathComponent("reduite-recouverte.png"), step: "tucked and covered")

        // The witness: listed or not, in a capture of the screen or not, its own image.
        if let witness = share.demoWitness {
            let id = CGWindowID(witness.windowNumber)
            let listed = (try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true))?
                .windows.contains { $0.windowID == id }
            Log.app.notice("share demo: tuck: witness sharing type \(witness.sharingType.rawValue), listed by SCShareableContent (on screen) \(listed.map { "\($0)" } ?? "?", privacy: .public)")
            // Over the demo's cover window: the capture holds no window of the user.
            let home = witness.frame.origin
            witness.setFrameOrigin(NSPoint(x: cover.frame.midX - witness.frame.width / 2,
                                           y: cover.frame.midY - witness.frame.height / 2))
            try? await Task.sleep(nanoseconds: 300_000_000)
            Log.app.notice("share demo: tuck: witness over the cover, in front of it \(inFront(witness.windowNumber, of: cover.windowNumber))")
            await writeScreen(under: witness, to: folder.appendingPathComponent("ecran-sous-temoin.png"), step: "screen under the witness")
            witness.sharingType = .readOnly
            try? await Task.sleep(nanoseconds: 300_000_000)
            await writeWindow(id, to: folder.appendingPathComponent("temoin.png"), step: "witness")
            witness.sharingType = .none
            witness.setFrameOrigin(home)
        }

        // Multitool becomes active, as the popover or the settings make it, then another
        // process of this binary takes the activation and quits after 1 s.
        let before = sceneRank(share)
        let sentBack = share.demoSentBackOnActivation
        let sampler = share.sceneWindowNumber.map { RankSampler(window: $0) }
        sampler?.start()
        // The sampler's thread running before the activation.
        try? await Task.sleep(nanoseconds: 50_000_000)
        NSApp.activate(ignoringOtherApps: true)
        try? await Task.sleep(nanoseconds: 700_000_000)
        let samples = sampler?.stop() ?? "no scene"
        Log.app.notice("""
            share demo: tuck: Multitool activated: active \(NSApp.isActive), before \(before, privacy: .public), \
            ranks sampled \(samples, privacy: .public), after \(sceneRank(share), privacy: .public), \
            sent back \(share.demoSentBackOnActivation - sentBack) time(s)
            """)
        let thief = CaptureShareTest.stealActivation(seconds: 1)
        let until = Date().addingTimeInterval(1.5)
        while NSApp.isActive, Date() < until { try? await Task.sleep(nanoseconds: 50_000_000) }
        Log.app.notice("share demo: tuck: activation taken by pid \(thief?.processIdentifier ?? 0): active \(NSApp.isActive), \(sceneRank(share), privacy: .public)")
        thief?.waitUntilExit()

        if let pattern, let witness = share.demoWitness {
            // Over the shared region: the participants must not see it.
            witness.setFrameOrigin(NSPoint(x: pattern.frame.midX - witness.frame.width / 2,
                                           y: pattern.frame.midY - witness.frame.height / 2))
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            Log.app.notice("share demo: tuck: witness over the region, in front of the pattern \(inFront(witness.windowNumber, of: pattern.windowNumber)), filter \(share.demoFilter, privacy: .public), \(witnessState(), privacy: .public)")
            await writeScene(share, to: folder.appendingPathComponent("zone-avec-temoin.png"), step: "region with the witness")
            witness.sharingType = .readOnly
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await writeScene(share, to: folder.appendingPathComponent("zone-avec-temoin-capturable.png"),
                             step: "region with the witness capturable")
            witness.sharingType = .none
        }
        cover.orderOut(nil)

        // The transitions.
        share.showScene()
        try? await Task.sleep(nanoseconds: 500_000_000)
        place("shown from tucked")
        share.tuckScene()
        try? await Task.sleep(nanoseconds: 500_000_000)
        place("tucked again")
        share.parkScene()
        try? await Task.sleep(nanoseconds: 500_000_000)
        place("parked from tucked")
        share.tuckScene()
        try? await Task.sleep(nanoseconds: 500_000_000)
        place("tucked from parked")
        let witness = share.demoWitness?.windowNumber ?? 0
        if pattern != nil {
            share.demoFailStream()
            try? await Task.sleep(nanoseconds: 500_000_000)
            Log.app.notice("share demo: tuck: after a stream error: state \(String(describing: share.state), privacy: .public), place \(String(describing: share.scenePlace), privacy: .public), witness \(witness) listed \(isListed(witness)), scene \(share.sceneWindowNumber.map(String.init) ?? "none", privacy: .public)")
        } else {
            await share.stop()
            try? await Task.sleep(nanoseconds: 300_000_000)
            Log.app.notice("share demo: tuck: after the stop: state \(String(describing: share.state), privacy: .public), place \(String(describing: share.scenePlace), privacy: .public), witness \(witness) listed \(isListed(witness)), scene \(share.sceneWindowNumber.map(String.init) ?? "none", privacy: .public)")
        }
    }

    private static func sceneBounds(_ share: RegionShareController) -> String {
        guard let frame = share.sceneFrame else { return "none" }
        return "\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))×\(Int(frame.height))"
    }

    /// Among the windows of the normal level on screen, 0 in front.
    nonisolated static func rank(of window: Int) -> Int? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[CFString: Any]] ?? []
        return list.filter { ($0[kCGWindowLayer] as? Int) == 0 }.firstIndex { ($0[kCGWindowNumber] as? Int) == window }
    }

    private static func sceneRank(_ share: RegionShareController) -> String {
        let count = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[CFString: Any]] ?? [])
            .filter { ($0[kCGWindowLayer] as? Int) == 0 }.count
        let r = share.sceneWindowNumber.flatMap(rank(of:))
        return "scene rank \(r.map(String.init) ?? "-") of \(count) windows"
    }

    /// Whether `window` comes before `other` in the window list, all levels.
    private static func inFront(_ window: Int, of other: Int) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[CFString: Any]] ?? []
        guard let a = list.firstIndex(where: { ($0[kCGWindowNumber] as? Int) == window }),
              let b = list.firstIndex(where: { ($0[kCGWindowNumber] as? Int) == other }) else { return false }
        return a < b
    }

    private static func isOnScreen(_ window: Int) -> Bool {
        let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(window)) as? [[CFString: Any]])?.first
        return info?[kCGWindowIsOnscreen] as? Bool ?? false
    }

    private static func isListed(_ window: Int) -> Bool {
        window > 0 && !((CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(window)) as? [[CFString: Any]]) ?? []).isEmpty
    }

    /// The scene's rank, read on another thread every millisecond: a change, with its time.
    private final class RankSampler: @unchecked Sendable {
        private let window: Int
        private let lock = NSLock()
        private var running = true
        private var changes: [(ms: Double, rank: Int?)] = []
        init(window: Int) { self.window = window }

        func start() {
            let start = Date()
            Thread.detachNewThread { [self] in
                var last: Int?? = .none
                while lock.withLock({ running }) {
                    let r = ShareDemo.rank(of: window)
                    if last != .some(r) {
                        lock.withLock { changes.append((Date().timeIntervalSince(start) * 1000, r)) }
                        last = .some(r)
                    }
                    usleep(1000)
                }
            }
        }

        func stop() -> String {
            lock.withLock { running = false }
            return lock.withLock {
                changes.map { String(format: "%.0f ms: %@", $0.ms, $0.rank.map(String.init) ?? "-") }.joined(separator: ", ")
            }
        }
    }

    /// A window alone, as ScreenCaptureKit captures it, at its screen's scale.
    private static func writeWindow(_ id: CGWindowID, to url: URL, step: String) async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard let window = content.windows.first(where: { $0.windowID == id }) else { throw CocoaError(.fileNoSuchFile) }
            let scale = NSApp.window(withWindowNumber: Int(id))?.backingScaleFactor ?? 1
            let config = SCStreamConfiguration()
            config.width = Int((window.frame.width * scale).rounded())
            config.height = Int((window.frame.height * scale).rounded())
            config.showsCursor = false
            let shot = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window),
                                                                  configuration: config)
            Log.app.notice("share demo: \(step, privacy: .public): \(shot.width)×\(shot.height) px \(writePNG(shot, to: url), privacy: .public)")
        } catch {
            Log.app.error("share demo: \(step, privacy: .public): not captured: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The screen under a window and 20 points around, nothing excluded, as a screen capture
    /// of another app would see it.
    private static func writeScreen(under window: NSWindow, to url: URL, step: String) async {
        do {
            guard let screen = window.screen,
                  let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            else { throw CocoaError(.fileNoSuchFile) }
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard let display = content.displays.first(where: { $0.displayID == number.uint32Value }) else {
                throw CocoaError(.fileNoSuchFile)
            }
            let f = window.frame.insetBy(dx: -20, dy: -20)
            // Top left points of the display.
            let rect = CGRect(x: f.minX - screen.frame.minX, y: screen.frame.maxY - f.maxY, width: f.width, height: f.height)
            let config = SCStreamConfiguration()
            config.sourceRect = rect
            config.width = Int((rect.width * screen.backingScaleFactor).rounded())
            config.height = Int((rect.height * screen.backingScaleFactor).rounded())
            config.showsCursor = false
            let shot = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display, excludingWindows: []),
                                                                  configuration: config)
            Log.app.notice("share demo: \(step, privacy: .public): \(shot.width)×\(shot.height) px \(writePNG(shot, to: url), privacy: .public)")
        } catch {
            Log.app.error("share demo: \(step, privacy: .public): not captured: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func writePNG(_ image: CGImage, to url: URL) -> String {
        let rep = NSBitmapImageRep(cgImage: image)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
            try png.write(to: url)
            return "written to \(url.path)"
        } catch {
            return "not written: \(error.localizedDescription)"
        }
    }

    /// `--share-apps`: the region limited to `apps`, then the whole region, limited again,
    /// limited without any app, without stopping the stream. The image received at each
    /// step is written to `folder` as a PNG.
    static func runApps(_ apps: [String], region: CGRect, screenIndex: Int, fps: Int, maxHeight: Int,
                        folder: URL) async {
        guard CGPreflightScreenCaptureAccess() else {
            Log.app.error("share demo: Screen Recording permission missing")
            return
        }
        guard NSScreen.screens.indices.contains(screenIndex) else {
            Log.app.error("share demo: no screen \(screenIndex)")
            return
        }
        let screen = NSScreen.screens[screenIndex]
        await logShareableApps()
        let pattern = RecordDemo.PatternWindow(region: RecordDemo.region, screen: screen, moving: true)
        pattern.orderFrontRegardless()
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        let share = RegionShareController.shared
        let latest = LatestFrame()
        let subscription = share.framePublisher.sink { buffer in
            MainActor.assumeIsolated { latest.buffer = buffer }
        }
        defer {
            subscription.cancel()
            pattern.close()
        }
        let keeping = pattern.windowNumber > 0 ? [CGWindowID(pattern.windowNumber)] : []
        await share.startDemo(region: region, screen: screen, fps: fps, maxHeight: maxHeight,
                              keeping: keeping, choice: .init(only: true, apps: apps))
        guard case .sharing = share.state else {
            Log.app.error("share demo: share not started: \(String(describing: share.state), privacy: .public)")
            return
        }
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        write(latest.buffer, to: folder.appendingPathComponent("apps.png"), step: "apps")
        Log.app.notice("""
            share demo: apps: filter \(share.demoFilter, privacy: .public), \
            \(share.demoCounts.received) images received since the start
            """)

        // A window of an included app opened after the filter: Multitool is included for
        // the pattern, so a 2nd pattern, still, at the left of the region, tells whether
        // the filter follows the windows an app opens later.
        let late = RecordDemo.PatternWindow(region: CGRect(x: region.minX + 20, y: region.maxY - 220, width: 240, height: 160),
                                            screen: screen, moving: false)
        late.orderFrontRegardless()
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        write(latest.buffer, to: folder.appendingPathComponent("nouvelle-fenetre.png"), step: "window opened later")
        late.close()
        try? await Task.sleep(nanoseconds: 500_000_000)

        // Each change goes through the controller's observer, its grouping and its update,
        // as a switch flipped in the pane, without writing the settings.
        func step(_ name: String, file: String, _ change: () -> Void) async {
            let passes = share.demoFilterPasses
            let posted = share.demoFiltersPosted
            let before = share.demoCounts.received
            let delayBefore = share.demoRestrictionDelay
            let asked = Date()
            change()
            let deadline = Date().addingTimeInterval(3)
            while share.demoFilterPasses == passes, Date() < deadline {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            let afterUpdate = share.demoCounts.received
            let passed = Date().timeIntervalSince(asked) * 1000
            // From the request to the filter posted, for a restriction.
            let restriction = share.demoRestrictionDelay.flatMap { $0 != delayBefore ? $0 * 1000 : nil }
            let timing = restriction.map { String(format: "restriction posted %.0f ms after the request", $0) }
                ?? String(format: "update ended %.0f ms after the request (grouped)", passed)
            // Only the frames of the new filter.
            latest.buffer = nil
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            write(latest.buffer, to: folder.appendingPathComponent(file), step: name)
            Log.app.notice("""
                share demo: \(name, privacy: .public): filter \(share.demoFilter, privacy: .public), \
                \(share.demoFilterPasses - passes) update(s), \(share.demoFiltersPosted - posted) filter(s) posted, \
                \(timing, privacy: .public), \
                state \(String(describing: share.state), privacy: .public), \
                \(afterUpdate - before) images received during the update, \
                \(share.demoCounts.received - afterUpdate) in the 1.5 s after
                """)
        }

        // 2 widening changes in a row: grouped in 1 update, the last choice wins.
        await step("whole region", file: "tout.png") {
            share.demoChoose(.init(only: false, apps: Array(apps.prefix(1))))
            share.demoChoose(.init(only: false, apps: apps))
        }
        await step("limited again", file: "retour.png") {
            share.demoChoose(.init(only: true, apps: apps))
        }
        await step("limited, no app", file: "noir.png") {
            share.demoChoose(.init(only: true, apps: []))
        }
        // Without the pattern: the filter of a real share with no app to show.
        await step("limited, no app, no pattern", file: "noir-sans-mire.png") {
            share.demoDropPattern()
        }
        await share.stop()
    }

    /// `--share-focus`: a share of `apps` followed by focus. The starting window, then the
    /// frontmost window of another app of the list posted through `requestFocus`, without
    /// activating that app, then a window of an app outside the list, which must be
    /// refused. Then the tracker's handlers, called as `NSWorkspace` would: a chosen app
    /// activated, an app outside the list activated. With `closeTest`, test apps of 2
    /// windows are launched without activation and added to the list: the wide window of
    /// the 1st is shown, closed, then the app quits. A 2nd test app shown then quits less
    /// than 5 s later. After the stop, a late signal of the stopped tracker. The images,
    /// as the scene shows them, go to `folder` as PNG.
    static func runFocus(_ apps: [String], screenIndex: Int, fps: Int, maxHeight: Int, folder: URL,
                         closeTest: [URL]) async {
        guard CGPreflightScreenCaptureAccess() else {
            Log.app.error("share demo: Screen Recording permission missing")
            return
        }
        guard NSScreen.screens.indices.contains(screenIndex) else {
            Log.app.error("share demo: no screen \(screenIndex)")
            return
        }
        let screen = NSScreen.screens[screenIndex]
        let testApps = closeTest.compactMap { Bundle(url: $0)?.bundleIdentifier }
        let testApp = testApps.first
        let chosen = Set(apps + testApps)
        // The picker drawn off screen, `apps` checked: no window, no activation.
        let pickerApps = RegionShareApps.withWindows()
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let renderer = ImageRenderer(content: AppPickerView(model: AppPickerModel(apps: pickerApps, checked: chosen),
                                                            onCancel: {}, onShare: { _ in }, scrolls: false))
        renderer.scale = 2
        if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? png.write(to: folder.appendingPathComponent("choix-des-apps.png"))
            Log.app.notice("share demo: focus: picker drawn, \(pickerApps.count) apps, \(Int(image.size.width))×\(Int(image.size.height)) points")
        }
        for app in apps {
            Log.app.notice("share demo: focus: frontmost window of \(app, privacy: .public): \(describe(RegionShareController.frontmostWindow(of: [app])), privacy: .public)")
        }
        let share = RegionShareController.shared
        let latest = LatestFrame()
        let subscription = share.framePublisher.sink { buffer in
            MainActor.assumeIsolated { latest.buffer = buffer }
        }
        defer { subscription.cancel() }
        await share.startFocusDemo(apps: chosen, screen: screen, fps: fps, maxHeight: maxHeight)
        guard case .sharing = share.state else {
            Log.app.error("share demo: share not started: \(String(describing: share.state), privacy: .public)")
            return
        }
        let started = share.demoFocusShown
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        Log.app.notice("share demo: focus: starting window: \(frameInfo(latest.buffer), privacy: .public)")
        await writeScene(share, to: folder.appendingPathComponent("depart.png"), step: "starting window")
        let size = share.demoCounts.imageSize
        Log.app.notice("""
            share demo: focus: start on \(share.demoFocusLog, privacy: .public), \
            \(describe(started), privacy: .public), \(share.demoCounts.received) images received in 2 s, \
            image \(Int(size.width))×\(Int(size.height)) px, \(share.demoSettings, privacy: .public)
            """)

        // Through the tracker's path: the request, its grouping, the gate, the update.
        func change(_ name: String, file: String?, _ target: RegionShareController.FocusTarget) async {
            await step(name, file: file) { share.requestFocus(target) }
        }
        // `trigger` leads to a focus update: a request, a tracker signal, a window closed.
        func step(_ name: String, file: String?, _ trigger: () -> Void) async {
            let passes = share.demoFocusPasses
            let posted = share.demoFocusPosted
            let stream = share.demoStream
            let before = share.demoCounts.received
            let restarts = share.demoFocusRestarts
            var states = Set<String>()
            let asked = Date()
            trigger()
            let deadline = asked.addingTimeInterval(3)
            while share.demoFocusPasses == passes, share.demoFocusRestarts == restarts, Date() < deadline {
                states.insert(String(describing: share.state))
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            let ended = Date().timeIntervalSince(asked) * 1000
            let afterUpdate = share.demoCounts.received
            // Only the frames of the new filter.
            latest.buffer = nil
            let updateEnd = Date()
            var firstFrame: Double?
            while Date().timeIntervalSince(updateEnd) < 1.5 {
                states.insert(String(describing: share.state))
                if firstFrame == nil, share.demoCounts.received > afterUpdate {
                    firstFrame = Date().timeIntervalSince(updateEnd) * 1000
                }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            if let file {
                Log.app.notice("share demo: focus: \(name, privacy: .public): \(frameInfo(latest.buffer), privacy: .public)")
                await writeScene(share, to: folder.appendingPathComponent(file), step: name)
            }
            let didPost = share.demoFocusPosted > posted
            let delays = didPost
                ? String(format: "request to filter posted %.0f ms (content read %.0f ms, updateContentFilter %.0f ms)",
                         (share.demoFocusDelay ?? 0) * 1000, (share.demoFocusReadDelay ?? 0) * 1000,
                         (share.demoFocusCallDelay ?? 0) * 1000)
                : "nothing posted"
            let first = firstFrame.map { String(format: "first image %.0f ms after the update", $0) } ?? "no image after the update"
            Log.app.notice("""
                share demo: focus: \(name, privacy: .public): \(share.demoFocusLog, privacy: .public), \
                \(share.demoFocusPasses - passes) update(s), \(share.demoFocusPosted - posted) window(s) posted, \
                update ended \(ended, format: .fixed(precision: 0)) ms after the request, \(delays, privacy: .public), \
                states \(states.sorted().joined(separator: "/"), privacy: .public), \
                same stream \(share.demoStream != nil && share.demoStream == stream), \
                \(share.demoFocusRestarts - restarts) stream restart(s)\
                \(share.demoFocusRestarts > restarts ? String(format: " in %.0f ms", (share.demoFocusRestartDelay ?? 0) * 1000) : "", privacy: .public), \
                \(afterUpdate - before) images received during the update (counted again after a restart), \
                \(share.demoCounts.received - afterUpdate) in the 1.5 s after, \(first, privacy: .public), \
                shown \(describe(share.demoFocusShown), privacy: .public)
                """)
        }

        // Another app of the list, without activating it: its frontmost window.
        let shownApp = started.flatMap(ownerBundleID)
        let other = apps.first(where: { $0 != shownApp && RegionShareController.frontmostWindow(of: [$0]) != nil })
        let target = other.flatMap { RegionShareController.frontmostWindow(of: [$0]) }
        if let other, let target {
            await change("window of \(other)", file: "changement.png", .window(target))
        } else {
            Log.app.notice("share demo: focus: no window of another app of the list, no change")
        }

        // Outside the list: the gate refuses it, the window shown stays.
        let others = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)).subtracting(chosen)
        let outsideApp = NSWorkspace.shared.runningApplications.first {
            $0.bundleIdentifier.map(others.contains) == true && $0.processIdentifier != getpid()
                && RegionShareController.frontmostWindow(of: [$0.bundleIdentifier!]) != nil
        }
        if let outside = RegionShareController.frontmostWindow(of: others) {
            let shown = share.demoFocusShown
            await change("window outside the list, \(describe(outside))", file: nil, .window(outside))
            Log.app.notice("share demo: focus: window outside the list \(share.demoFocusShown == shown ? "refused, image kept" : "POSTED", privacy: .public)")
        }

        // The tracker's handlers, as NSWorkspace calls them, without activating anything.
        if let tracker = share.demoTracker {
            if let started, let pid = ownerPID(started), let app = NSRunningApplication(processIdentifier: pid) {
                await step("tracker: chosen app \(app.bundleIdentifier ?? "?") activated", file: nil) {
                    tracker.demoActivated(app)
                }
                Log.app.notice("share demo: focus: tracker observes pid \(tracker.observedPID.map { "\($0)" } ?? "none", privacy: .public), AX observers \(FocusTracker.liveAXObservers)")
            }
            if let outsideApp {
                let shown = share.demoFocusShown
                let passes = share.demoFocusPasses
                tracker.demoActivated(outsideApp)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                Log.app.notice("""
                    share demo: focus: tracker: app outside the list \(outsideApp.bundleIdentifier ?? "?", privacy: .public) activated: \
                    \(share.demoFocusPasses - passes) update(s), image \(share.demoFocusShown == shown ? "kept" : "CHANGED", privacy: .public), \
                    shown \(describe(share.demoFocusShown), privacy: .public), \
                    tracker observes \(tracker.observedPID.map { "pid \($0)" } ?? "nothing", privacy: .public), AX observers \(FocusTracker.liveAXObservers)
                    """)
            }
        }

        // Back and forth between the 2 windows: the spread of the delay.
        if let first = started, let target {
            var delays: [String] = []
            for i in 0..<4 {
                let posted = share.demoFocusPosted
                share.requestFocus(.window(i % 2 == 0 ? first : target))
                let deadline = Date().addingTimeInterval(3)
                while share.demoFocusPosted == posted, Date() < deadline {
                    try? await Task.sleep(nanoseconds: 10_000_000)
                }
                delays.append(share.demoFocusPosted > posted
                    ? String(format: "%.0f (read %.0f, update %.0f)", (share.demoFocusDelay ?? 0) * 1000,
                             (share.demoFocusReadDelay ?? 0) * 1000, (share.demoFocusCallDelay ?? 0) * 1000)
                    : "not posted")
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            Log.app.notice("""
                share demo: focus: back and forth done, delays in ms \(delays.joined(separator: ", "), privacy: .public), \
                state \(String(describing: share.state), privacy: .public)
                """)
        }

        // A window shown that closes, then its app that quits: the share goes on.
        if let testApp {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            for url in closeTest {
                _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            }
            var wide: CGWindowID?
            for _ in 0..<50 where wide == nil {
                try? await Task.sleep(nanoseconds: 100_000_000)
                wide = RegionShareController.frontmostWindow(of: [testApp])
            }
            if let wide {
                Log.app.notice("share demo: focus: test app launched, frontmost window \(describe(wide), privacy: .public), active app \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?", privacy: .public)")
                await change("wide window of the test app", file: "fenetre-large.png", .window(wide))
                let center = DistributedNotificationCenter.default()
                await step("window shown closed", file: "apres-fermeture.png") {
                    center.postNotificationName(.init("\(testApp).close1"), object: nil, deliverImmediately: true)
                }
                Log.app.notice("share demo: focus: closed window \(wide) still listed by the window server: \(RegionShareController.demoWindowListed(wide))")
                // The test app's other window shown, if another app came in front.
                if let second = RegionShareController.frontmostWindow(of: [testApp]), share.demoFocusShown != second {
                    await change("2nd window of the test app", file: nil, .window(second))
                }
                await step("app of the window shown quit", file: "apres-quitter.png") {
                    center.postNotificationName(.init("\(testApp).quit"), object: nil, deliverImmediately: true)
                }
                // Waits for the watch: the test app's window may have been shown or not.
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                Log.app.notice("share demo: focus: after the test, state \(String(describing: share.state), privacy: .public), shown \(describe(share.demoFocusShown), privacy: .public)")
                // A 2nd test app, now shown, quits less than 5 s after the 1st: the share goes on.
                if let other = testApps.dropFirst().first(where: { app in
                    share.demoFocusShown.flatMap(ownerBundleID) == app
                }) {
                    await step("2nd test app quit, less than 5 s after the 1st", file: "apres-quitter-2.png") {
                        center.postNotificationName(.init("\(other).quit"), object: nil, deliverImmediately: true)
                    }
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    Log.app.notice("share demo: focus: after the 2nd quit, state \(String(describing: share.state), privacy: .public), shown \(describe(share.demoFocusShown), privacy: .public)")
                }
            } else {
                Log.app.error("share demo: focus: test app without a window")
            }
        }

        // Lot 4: the app of the window shown removed from the list during the share.
        if let url = closeTest.first, let testApp {
            await removalSteps(share, testApp: testApp, url: url, folder: folder)
        }

        let tracker = share.demoTracker
        // Lot 4: tucked, then stopped with the witness open.
        await tuckSteps(share, folder: folder, witnessOver: nil)
        await share.stop()
        Log.app.notice("""
            share demo: focus: stopped, state \(String(describing: share.state), privacy: .public), \
            trackers alive \(FocusTracker.live), AX observers \(FocusTracker.liveAXObservers)
            """)
        // A late signal of the stopped tracker reaches nothing.
        if let tracker, let started, let pid = ownerPID(started), let app = NSRunningApplication(processIdentifier: pid) {
            let passes = share.demoFocusPasses
            tracker.demoActivated(app)
            try? await Task.sleep(nanoseconds: 500_000_000)
            Log.app.notice("""
                share demo: focus: late signal after the stop: \(share.demoFocusPasses - passes) update(s), \
                state \(String(describing: share.state), privacy: .public), AX observers \(FocusTracker.liveAXObservers)
                """)
        }
    }

    private static func ownerPID(_ window: CGWindowID) -> pid_t? {
        guard let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, window) as? [[CFString: Any]])?.first
        else { return nil }
        return info[kCGWindowOwnerPID] as? pid_t
    }

    /// The scene as ScreenCaptureKit captures it for a visio app, its title bar cut off:
    /// what the participants see.
    private static func writeScene(_ share: RegionShareController, to url: URL, step: String) async {
        do {
            guard let number = share.sceneWindowNumber else { throw CocoaError(.fileWriteUnknown) }
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard let window = content.windows.first(where: { $0.windowID == CGWindowID(number) }) else {
                throw CocoaError(.fileNoSuchFile)
            }
            let scale = share.demoSceneScale
            let image = share.demoCounts.imageSize
            let config = SCStreamConfiguration()
            config.width = Int((window.frame.width * scale).rounded())
            config.height = Int((window.frame.height * scale).rounded())
            config.showsCursor = false
            let shot = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window),
                                                                  configuration: config)
            // The content is the bottom of the window, 1 point per image pixel.
            let contentHeight = min(CGFloat(shot.height), image.height)
            guard let cropped = shot.cropping(to: CGRect(x: 0, y: CGFloat(shot.height) - contentHeight,
                                                         width: CGFloat(shot.width), height: contentHeight))
            else { throw CocoaError(.fileWriteUnknown) }
            let rep = NSBitmapImageRep(cgImage: cropped)
            guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try png.write(to: url)
            Log.app.notice("share demo: \(step, privacy: .public): scene \(rep.pixelsWide)×\(rep.pixelsHigh) px written to \(url.path, privacy: .public)")
        } catch {
            Log.app.error("share demo: \(step, privacy: .public): scene not captured: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Where ScreenCaptureKit put the window in the image, as the frame says.
    private static func frameInfo(_ buffer: CMSampleBuffer?) -> String {
        guard let buffer,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let info = attachments.first else { return "no frame info" }
        let rect = (info[.contentRect] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
        return "frame content rect \(rect.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))×\(Int($0.height))" } ?? "?"), "
            + "content scale \(info[.contentScale] as? Double ?? -1), scale factor \(info[.scaleFactor] as? Double ?? -1)"
    }

    private static func ownerBundleID(_ window: CGWindowID) -> String? {
        guard let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, window) as? [[CFString: Any]])?.first,
              let pid = info[kCGWindowOwnerPID] as? pid_t else { return nil }
        return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
    }

    /// A window as the window server lists it: number, app and size in points.
    private static func describe(_ window: CGWindowID?) -> String {
        guard let window else { return "none" }
        guard let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, window) as? [[CFString: Any]])?.first
        else { return "window \(window), not listed" }
        let bounds = (info[kCGWindowBounds] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } ?? .zero
        return "window \(window) of \(info[kCGWindowOwnerName] as? String ?? "?"), "
            + "\(Int(bounds.minX)),\(Int(bounds.minY)) \(Int(bounds.width))×\(Int(bounds.height)) points"
    }

    @MainActor
    private final class LatestFrame {
        var buffer: CMSampleBuffer?
    }

    private static func write(_ buffer: CMSampleBuffer?, to url: URL, step: String) {
        guard let pixels = buffer.flatMap(CMSampleBufferGetImageBuffer) else {
            Log.app.error("share demo: \(step, privacy: .public): no image received")
            return
        }
        // Where the filter keeps no window the frame is transparent: the scene shows it over
        // its black layer, so does the PNG.
        let frame = CIImage(cvPixelBuffer: pixels)
        let rep = NSBitmapImageRep(ciImage: frame.composited(over: CIImage(color: .black).cropped(to: frame.extent)))
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
            try png.write(to: url)
            Log.app.notice("share demo: \(step, privacy: .public): \(rep.pixelsWide)×\(rep.pixelsHigh) px written to \(url.path, privacy: .public)")
        } catch {
            Log.app.error("share demo: \(step, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Whether ScreenCaptureKit lists apps without a window: a checked app just launched
    /// has none yet.
    private static func logShareableApps() async {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        else { return }
        let withWindows = Set(content.windows.compactMap { $0.owningApplication?.processID })
        let without = content.applications.filter { !withWindows.contains($0.processID) }
        // Chrome's web apps (Meet as an app): listed on their own, or as Chrome.
        let webApps = content.applications.filter { $0.bundleIdentifier.hasPrefix("com.google.Chrome.app.") }.map { app in
            "\(app.applicationName) \(app.bundleIdentifier): "
                + "\(content.windows.filter { $0.owningApplication?.processID == app.processID }.count) window(s)"
        }
        Log.app.notice("""
            share demo: shareable content: \(content.applications.count) apps, \(without.count) without a window \
            (e.g. \(without.prefix(5).map(\.bundleIdentifier).joined(separator: ", "), privacy: .public)), \
            Chrome web apps: \(webApps.isEmpty ? "none" : webApps.joined(separator: "; "), privacy: .public)
            """)
    }

    /// The scene as the window server lists it: what the visio app's picker sees.
    private static func logScene(_ step: String, _ share: RegionShareController) {
        guard let number = share.sceneWindowNumber,
              let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(number))
                as? [[CFString: Any]])?.first
        else {
            Log.app.error("share demo: scene \(step, privacy: .public): not in the window list")
            return
        }
        let bounds = (info[kCGWindowBounds] as? [String: CGFloat]).map {
            "\(Int($0["X"] ?? 0)),\(Int($0["Y"] ?? 0)) \(Int($0["Width"] ?? 0))×\(Int($0["Height"] ?? 0))"
        } ?? "?"
        Log.app.notice("""
            share demo: scene \(step, privacy: .public): name \(info[kCGWindowName] as? String ?? "?", privacy: .public), \
            layer \(info[kCGWindowLayer] as? Int ?? -1), alpha \(info[kCGWindowAlpha] as? Double ?? -1), \
            on screen \(info[kCGWindowIsOnscreen] as? Bool ?? false), bounds \(bounds, privacy: .public)
            """)
    }

    /// The whole screen at each height limit: the limit holds, the proportions stay.
    private static func geometryChecks(screen: NSScreen) {
        let region = CGRect(origin: .zero, size: screen.frame.size)
        for limit in Settings.regionShareMaxHeightChoices {
            guard let g = RegionShareController.geometry(region: region, screen: screen, maxHeight: limit) else {
                Log.app.error("share demo: geometry at \(limit): none")
                continue
            }
            let ratio = Double(g.width) / Double(g.height) / (region.width / region.height)
            Log.app.notice("""
                share demo: geometry of the whole screen at limit \(limit): \(g.width)×\(g.height) px, \
                scalesToFit \(g.scalesToFit), proportion kept within \(abs(ratio - 1) * 100, format: .fixed(precision: 2)) %
                """)
        }
    }

    /// User and system CPU time of Multitool since its launch, in seconds.
    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }
}

/// `--capture-share-test`: a region capture started as the shortcut starts it, without a
/// share, during a share of a region, during a share of apps. The selector gets one
/// synthetic drag of 320 × 180 points: a capture of that size must come out, and the
/// share must go on. The image never reaches the gallery.
@MainActor
enum CaptureShareTest {
    /// The drag, from the top left corner of the selector's screen, in points.
    private static let drag = CGRect(x: 150, y: 150, width: 320, height: 180)

    static func run(folder: URL, focusApps: [String]?, stealActivation: Bool) async {
        // Never asks: the permissions are the user's to give.
        guard CGPreflightScreenCaptureAccess() else {
            Log.screenshot.error("capture share test: Screen Recording permission missing")
            return
        }
        guard CGPreflightPostEventAccess() else {
            Log.screenshot.error("capture share test: permission to post events missing")
            return
        }
        guard let screen = NSScreen.screens.first else { return }
        // The launch settles.
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        var results: [String] = []
        results.append(await probe("no share", share: nil, steal: stealActivation, folder: folder))

        let share = RegionShareController.shared
        let pattern = RecordDemo.PatternWindow(region: RecordDemo.region, screen: screen, moving: true)
        pattern.orderFrontRegardless()
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        let keeping = pattern.windowNumber > 0 ? [CGWindowID(pattern.windowNumber)] : []
        await share.startDemo(region: RecordDemo.region, screen: screen, fps: 15, maxHeight: 1080, keeping: keeping)
        if case .sharing = share.state {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            results.append(await probe("region share", share: share, steal: stealActivation, folder: folder))
        } else {
            Log.screenshot.error("capture share test: region share not started: \(String(describing: share.state), privacy: .public)")
            results.append("region share: not started")
        }
        await share.stop()
        pattern.close()

        if let focusApps, !focusApps.isEmpty {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            await share.startFocusDemo(apps: Set(focusApps), screen: screen, fps: 15, maxHeight: 1080)
            if case .sharing = share.state {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                results.append(await probe("apps share", share: share, steal: stealActivation, folder: folder))
            } else {
                Log.screenshot.error("capture share test: apps share not started: \(String(describing: share.state), privacy: .public)")
                results.append("apps share: not started")
            }
            await share.stop()
        }
        Log.screenshot.notice("capture share test: done: \(results.joined(separator: " | "), privacy: .public)")
    }

    /// One capture, one drag. Returns the outcome in a line. `steal`: another process takes
    /// the activation between the selector and the drag.
    private static func probe(_ step: String, share: RegionShareController?, steal: Bool, folder: URL) async -> String {
        let module = ScreenshotModule.shared
        var image: CGImage?
        module.demoImageSink = { image = $0 }
        defer { module.demoImageSink = nil }
        let receivedBefore = share?.demoCounts.received ?? 0
        Log.screenshot.notice("capture share test: \(step, privacy: .public): before: \(state(), privacy: .public)")
        module.captureRegion()
        Log.screenshot.notice("capture share test: \(step, privacy: .public): right after show: \(state(), privacy: .public)")
        // The window server shows an opened window after a short while.
        try? await Task.sleep(nanoseconds: 500_000_000)
        Log.screenshot.notice("capture share test: \(step, privacy: .public): 0.5 s after show: \(state(), privacy: .public)")
        var thief: Process?
        defer { thief?.terminate() }
        if steal {
            thief = stealActivation()
            let until = Date().addingTimeInterval(1.5)
            while NSApp.isActive, Date() < until { try? await Task.sleep(nanoseconds: 50_000_000) }
            Log.screenshot.notice("capture share test: \(step, privacy: .public): activation taken by pid \(thief?.processIdentifier ?? 0): \(state(), privacy: .public)")
        }

        guard let window = module.demoSelectorWindow, let selectorScreen = window.screen,
              isOnScreen(CGWindowID(window.windowNumber)) else {
            module.demoCancelSelection()
            let outcome = "\(step): no selector on screen, no drag posted"
            Log.screenshot.error("capture share test: \(outcome, privacy: .public)")
            return outcome
        }
        await postDrag(on: selectorScreen)
        let deadline = Date().addingTimeInterval(3)
        while image == nil, module.demoSelectorWindow != nil || module.demoBusy, Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        Log.screenshot.notice("capture share test: \(step, privacy: .public): after the drag: \(state(), privacy: .public)")

        let outcome: String
        if let image {
            let expected = "\(Int(drag.width * selectorScreen.backingScaleFactor))×\(Int(drag.height * selectorScreen.backingScaleFactor))"
            let file = folder.appendingPathComponent(step.replacingOccurrences(of: " ", with: "-") + ".png")
            outcome = "\(step): image \(image.width)×\(image.height) px (\(expected) expected), \(write(image, to: file))"
        } else if module.demoSelectorWindow != nil {
            module.demoCancelSelection()
            outcome = "\(step): no image, the selector was still shown 3 s after the drag"
        } else {
            outcome = "\(step): no image, the selector closed without a selection"
        }
        var line = outcome
        if let share {
            // The share goes on: still sharing, images still received.
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            line += ", share \(String(describing: share.state)), \(share.demoCounts.received - receivedBefore) images received during the step"
        }
        Log.screenshot.notice("capture share test: \(line, privacy: .public)")
        return line
    }

    /// This binary again, in `--activation-thief` mode: it activates itself for `seconds`, then quits.
    static func stealActivation(seconds: Int = 3) -> Process? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        process.arguments = ["--activation-thief", "\(seconds)"]
        do {
            try process.run()
            return process
        } catch {
            Log.screenshot.error("capture share test: activation thief not started: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// The app's activation, the key window, the selector and its rank in the window list.
    private static func state() -> String {
        let module = ScreenshotModule.shared
        let front = NSWorkspace.shared.frontmostApplication
        let frontName = front.map { $0.processIdentifier == getpid() ? "this build" : ($0.bundleIdentifier ?? $0.localizedName ?? "?") } ?? "none"
        let key = NSApp.keyWindow.map { "\($0.windowNumber) \($0.title.isEmpty ? String(describing: type(of: $0)) : $0.title)" } ?? "none"
        var text = "app active \(NSApp.isActive), frontmost app \(frontName), key window \(key), busy \(module.demoBusy)"
        guard let selector = module.demoSelectorWindow else { return text + ", no selector" }
        text += ", selector \(selector.windowNumber) visible \(selector.isVisible) key \(selector.isKeyWindow)"
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[CFString: Any]] ?? []
        guard let rank = list.firstIndex(where: { ($0[kCGWindowNumber] as? Int) == selector.windowNumber }) else {
            return text + ", not in the on-screen window list"
        }
        let layer = list[rank][kCGWindowLayer] as? Int ?? -1
        // The windows in front of it, on its screen or not: a higher layer covers it.
        let ahead = list[..<rank].filter { ($0[kCGWindowLayer] as? Int ?? 0) >= layer }.map {
            "\($0[kCGWindowOwnerName] as? String ?? "?") layer \($0[kCGWindowLayer] as? Int ?? -1)"
        }
        return text + ", rank \(rank) layer \(layer), windows of its layer or above in front: "
            + (ahead.isEmpty ? "none" : ahead.joined(separator: ", "))
    }

    private static func isOnScreen(_ id: CGWindowID) -> Bool {
        let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[CFString: Any]])?.first
        return info?[kCGWindowIsOnscreen] as? Bool ?? false
    }

    /// Down, 2 drags, up, about 250 ms in all, then the pointer back where it was.
    private static func postDrag(on screen: NSScreen) async {
        let mainHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        // Global display coordinates: top left origin, on the main screen.
        let origin = CGPoint(x: screen.frame.minX, y: mainHeight - screen.frame.maxY)
        let start = CGPoint(x: origin.x + drag.minX, y: origin.y + drag.minY)
        let end = CGPoint(x: origin.x + drag.maxX, y: origin.y + drag.maxY)
        let middle = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        let pointer = CGEvent(source: nil)?.location
        let source = CGEventSource(stateID: .hidSystemState)
        let steps: [(CGEventType, CGPoint)] = [(.leftMouseDown, start), (.leftMouseDragged, middle),
                                               (.leftMouseDragged, end), (.leftMouseUp, end)]
        for (type, point) in steps {
            CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
                .post(tap: .cghidEventTap)
            // The app handles each event as it comes, as with a real drag.
            try? await Task.sleep(nanoseconds: 80_000_000)
        }
        if let pointer { CGWarpMouseCursorPosition(pointer) }
        Log.screenshot.notice("capture share test: drag posted from \(Int(start.x)),\(Int(start.y)) to \(Int(end.x)),\(Int(end.y)), pointer put back")
    }

    private static func write(_ image: CGImage, to url: URL) -> String {
        let rep = NSBitmapImageRep(cgImage: image)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
            try png.write(to: url)
            return "written to \(url.path)"
        } catch {
            return "not written: \(error.localizedDescription)"
        }
    }
}

/// `--snapshot`: the frontmost window drawn into a PNG.
@MainActor
enum WindowSnapshot {
    @discardableResult
    static func write(to path: String) -> Bool {
        guard let view = NSApp.windows.first(where: { $0.isVisible && $0.level == .normal })?.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: URL(fileURLWithPath: path))) != nil
    }
}

/// `--montage-demo`: the record demo's recording, edited, rendered and exported,
/// each check of the lot 4 brief written to the log as PASS or FAIL.
@MainActor
enum MontageDemo {
    static func run(seconds: Double, exportFolder folder: URL, snapshot: String?) async {
        let (passed, failed) = timelineChecks()
        Log.screenshot.info("montage demo: timeline checks: \(passed) passed, \(failed) failed")
        var results: [Bool] = [failed == 0]
        func check(_ name: String, _ ok: Bool, _ detail: String) {
            results.append(ok)
            Log.screenshot.info("montage demo: \(ok ? "PASS" : "FAIL", privacy: .public) \(name, privacy: .public): \(detail, privacy: .public)")
        }
        func size(_ url: URL) -> Int64 {
            (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        }
        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

        let store = CaptureStore.shared
        guard let item = await RecordDemo.record(seconds: seconds, exportFolder: folder) else { return }
        let original = store.fileURL(for: item)
        let captureFolder = original.deletingLastPathComponent()
        guard let d = await MovieInfo.read(original)?.duration else {
            Log.screenshot.error("montage demo: recorded movie unreadable")
            return
        }
        let base = (item.fileName as NSString).deletingPathExtension
        let expected = (d - 2) / 2
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            // The bitrate rule: trims only, at speed 1, against the recorded movie.
            var trims = AnimationMontage()
            trims.start = 0.5
            trims.end = d - 0.5
            let trimmed = folder.appendingPathComponent(base + " rognures.mp4")
            var start = Date()
            try await AnimationExporter.writeMovie(movie: original, montage: trims, to: trimmed) { _ in }
            let trimSeconds = Date().timeIntervalSince(start)
            let trimmedDuration = await MovieInfo.read(trimmed)?.duration ?? 0
            let originalRate = Double(size(original)) * 8 / d
            let trimmedRate = trimmedDuration > 0 ? Double(size(trimmed)) * 8 / trimmedDuration : 0
            Log.screenshot.info("""
                montage demo: bitrate original \(Int(originalRate)) bit/s (\(size(original)) bytes, \(d) s), \
                trims only \(Int(trimmedRate)) bit/s (\(size(trimmed)) bytes, \(trimmedDuration) s, \
                rendered in \(trimSeconds) s), ratio \(trimmedRate / originalRate)
                """)
            check("bitrate", trimmedRate <= 2 * originalRate, "ratio \(trimmedRate / originalRate), 2 at most")

            // The montage: trims of 0.5 s, a cut of 1 s in the middle, speed 2.
            var montage = AnimationMontage()
            montage.start = 0.5
            montage.end = d - 0.5
            montage.cuts = [AnimationMontage.Cut(from: d / 2 - 0.5, to: d / 2 + 0.5)]
            montage.speed = 2
            start = Date()
            guard let kept = store.setMontage(montage, for: item) else {
                check("montage kept", false, "refused")
                return finish(results)
            }
            let rendered = await store.editedMovieURL(for: item)
            let renderSeconds = Date().timeIntervalSince(start)
            guard let rendered else {
                check("render", false, "no rendered movie")
                return finish(results)
            }
            let mp4 = folder.appendingPathComponent(base + " monté.mp4")
            try AnimationExporter.copyMovie(rendered, to: mp4)
            let mp4Duration = await MovieInfo.read(mp4)?.duration ?? 0
            check("edited MP4 duration", abs(mp4Duration - expected) <= 0.1,
                  "\(mp4Duration) s for \(expected) s expected, rendered in \(renderSeconds) s, \(size(mp4)) bytes")

            for step in [0.10, 0.04] {
                guard let current = store.items.first(where: { $0.id == item.id }),
                      let edited = current.editedDuration else { check("edited duration", false, "missing"); break }
                let fraction = AnimationExporter.gifWidthFractions.first {
                    AnimationExporter.gifFitsBudget(pixelWidth: current.pixelWidth, pixelHeight: current.pixelHeight,
                                                    scale: current.scale, duration: edited,
                                                    options: GIFOptions(widthFraction: $0, frameStep: step))
                }
                guard let fraction else { check("GIF at \(1 / step)", false, "no width within the budget"); continue }
                let options = GIFOptions(widthFraction: fraction, frameStep: step)
                let gif = folder.appendingPathComponent(base + " monté \(Int((1 / step).rounded())) ips.gif")
                start = Date()
                let estimate = try await AnimationExporter.estimateGIFBytes(movie: original, montage: kept,
                                                                            scale: current.scale, options: options)
                let estimateSeconds = Date().timeIntervalSince(start)
                start = Date()
                try await AnimationExporter.writeGIF(movie: original, montage: kept, scale: current.scale,
                                                     options: options, to: gif) { _ in }
                let gifSeconds = Date().timeIntervalSince(start)
                let source = CGImageSourceCreateWithURL(gif as CFURL, nil)
                let count = source.map(CGImageSourceGetCount) ?? 0
                let properties = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
                let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
                let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
                let pixels = AnimationExporter.gifPixelSize(pixelWidth: current.pixelWidth,
                                                            pixelHeight: current.pixelHeight,
                                                            scale: current.scale, options: options)
                let expectedImages = expected / step
                let actual = size(gif)
                let gap = actual > 0 ? Double(estimate - actual) / Double(actual) * 100 : 100
                let name = "GIF at \(1 / step) images per second"
                check(name + " images", abs(Double(count) - expectedImages) <= 1,
                      "\(count) images for \(expectedImages) expected, written in \(gifSeconds) s")
                check(name + " size", width == Int(pixels.width) && height == Int(pixels.height),
                      "\(width)×\(height) px for \(Int(pixels.width))×\(Int(pixels.height)) expected")
                check(name + " estimate", abs(gap) < 25,
                      "estimated \(estimate) bytes in \(estimateSeconds) s, actual \(actual) bytes, gap \(gap) %")
            }

            let renderedFolder = captureFolder.appendingPathComponent("rendered", isDirectory: true)
            let montageFile = captureFolder.appendingPathComponent("montage.json")
            check("files", exists(montageFile) && exists(renderedFolder.appendingPathComponent(item.fileName))
                    && exists(renderedFolder.appendingPathComponent("montage.json")),
                  "montage.json, rendered/<fileName>, rendered/montage.json")
            store.saveNow()
            let index = AppInfo.supportDirectory("Captures").appendingPathComponent("index.json")
            let entries = (try? Data(contentsOf: index))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? []
            let entry = entries.first { $0["id"] as? String == item.id.uuidString }
            check("index", entry?["editedDuration"] is Double,
                  "editedDuration \(String(describing: entry?["editedDuration"]))")

            // Back to the recorded movie.
            store.setMontage(AnimationMontage(), for: item)
            check("reset", !exists(montageFile) && !exists(renderedFolder), "montage.json and rendered/ removed")
            guard let plain = await store.editedMovieURL(for: item) else {
                check("plain MP4", false, "no movie")
                return finish(results)
            }
            let plainCopy = folder.appendingPathComponent(base + " sans montage.mp4")
            try AnimationExporter.copyMovie(plain, to: plainCopy)
            check("plain MP4", size(plainCopy) == size(original),
                  "\(size(plainCopy)) bytes for \(size(original)) bytes recorded")

            // Edited again: the window opens on the edited animation.
            store.setMontage(kept, for: item)
            CaptureWindowController.shared.show(selecting: item.id)
            await editorChecks(item: item, kept: kept, duration: d, check: check)
        } catch {
            check("export", false, String(describing: error))
        }
        finish(results)
        guard let snapshot else { return }
        // The render done, the band's thumbnails and the player's composition get their time.
        let ready = await store.editedMovieURL(for: item) != nil
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        let written = WindowSnapshot.write(to: snapshot)
        Log.screenshot.info("montage demo: snapshot \(written ? "written" : "FAILED", privacy: .public), render ready \(ready)")
    }

    /// Pass B: the window's montage editor on the edited animation. Ends on `kept`.
    private static func editorChecks(item: CaptureItem, kept: AnimationMontage, duration d: Double,
                                     check: (String, Bool, String) -> Void) async {
        let store = CaptureStore.shared
        let model = CaptureWindowController.shared.model
        let editor = model.montageEditor
        func stored() -> AnimationMontage {
            store.items.first { $0.id == item.id }.map { store.montage(for: $0) } ?? AnimationMontage()
        }
        check("editor loaded", editor.item?.id == item.id && editor.montage == kept && !editor.canUndo,
              "montage of the animation, empty history")

        editor.setSpeed(4)
        let edited = store.items.first { $0.id == item.id }?.editedDuration ?? 0
        check("editor speed", editor.montage.speed == 4 && stored().speed == 4 && editor.canUndo
                && abs(edited - kept.timeline(duration: d).duration / 2) < 1e-6,
              "speed 4 saved, edited duration \(edited) s")
        editor.undo()
        check("editor undo", editor.montage == kept && stored() == kept && editor.canRedo && !editor.canUndo,
              "back to speed \(stored().speed)")
        editor.redo()
        check("editor redo", editor.montage.speed == 4 && stored().speed == 4 && editor.canUndo && !editor.canRedo,
              "speed \(stored().speed)")
        editor.undo()

        // A passage of the first kept range removed, then restored by a click in it.
        let first = kept.timeline(duration: d).kept[0]
        let third = (first.upperBound - first.lowerBound) / 3
        let passage = (first.lowerBound + third)...(first.upperBound - third)
        editor.removeSelection()
        check("editor nothing selected", editor.montage == kept && editor.canRedo,
              "⌫ without a selection does nothing")
        editor.select(passage)
        editor.removeSelection()
        check("editor cut", stored().cuts.count == kept.cuts.count + 1 && editor.selection == nil && editor.canUndo,
              "\(stored().cuts.count) cuts saved")
        // The player reloads and resumes 1 s before the joint of the new cut.
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        let joint = stored().timeline(duration: d).editedTime(ofMovieTime: passage.lowerBound) ?? 0
        let now = model.player?.currentTime().seconds ?? -1
        Log.screenshot.info("montage demo: player at \(now) s 1 s after the cut, resumed from \(max(0, joint - 1)) s")
        let middle = (passage.lowerBound + passage.upperBound) / 2
        editor.click(at: middle)
        check("editor restorable", editor.restorableTime == middle, "a click in the cut can restore it")
        editor.restoreCut(at: middle)
        check("editor restore", stored().cuts.count == kept.cuts.count, "\(stored().cuts.count) cuts saved")
        editor.undo()
        editor.undo()
        check("editor undo twice", editor.montage == kept && stored() == kept && editor.canRedo,
              "back to the demo's montage")

        // Refused: it would keep less than the minimum. Nothing changes, no undo step.
        let canUndo = editor.canUndo
        editor.setEnd(kept.start + AnimationMontage.minimumKept / 4, final: true)
        check("editor refused", editor.montage == kept && stored() == kept && editor.canUndo == canUndo,
              "end at \(kept.start + AnimationMontage.minimumKept / 4) s refused")
    }

    private static func finish(_ results: [Bool]) {
        let passed = results.filter { $0 }.count
        Log.screenshot.info("montage demo: \(passed) checks passed, \(results.count - passed) failed")
    }

    /// The timeline on fixed cases, for a movie of 10 s.
    static func timelineChecks() -> (passed: Int, failed: Int) {
        var passed = 0, failed = 0
        func expect(_ name: String, _ ok: Bool) {
            if ok { passed += 1 } else {
                failed += 1
                Log.screenshot.error("montage demo: timeline check failed: \(name, privacy: .public)")
            }
        }
        func near(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 1e-9 } ?? false }
        func montage(_ start: Double, _ end: Double?, _ cuts: [(Double, Double)], _ speed: Double) -> AnimationMontage {
            var m = AnimationMontage()
            m.start = start
            m.end = end
            m.cuts = cuts.map { AnimationMontage.Cut(from: $0.0, to: $0.1) }
            m.speed = speed
            return m
        }

        // No cut.
        let plain = AnimationMontage().timeline(duration: 10)
        expect("empty montage is empty", AnimationMontage().isEmpty)
        expect("empty montage normalized", AnimationMontage().normalized(duration: 10) == AnimationMontage())
        expect("no cut kept", plain.kept == [0...10])
        expect("no cut duration", near(plain.duration, 10))
        expect("no cut edited time", near(plain.editedTime(ofMovieTime: 4), 4))
        expect("no cut movie time", near(plain.movieTime(ofEditedTime: 4), 4))
        expect("end trimmed to the movie's end is no trim", montage(0, 10, [], 1).normalized(duration: 10)?.isEmpty == true)

        // A cut in the middle, the start and end trimmed.
        let middle = montage(1, 9, [(4, 5)], 1).timeline(duration: 10)
        expect("cut kept", middle.kept == [1...4, 5...9])
        expect("cut duration", near(middle.duration, 7))
        expect("before the start", near(middle.editedTime(ofMovieTime: 0.5), 0))
        expect("frame in a cut", near(middle.editedTime(ofMovieTime: 4.5), 3))
        expect("after the cut", near(middle.editedTime(ofMovieTime: 6), 4))
        expect("after the end", middle.editedTime(ofMovieTime: 9.5) == nil)
        expect("movie time at the joint", near(middle.movieTime(ofEditedTime: 3), 5))
        expect("movie time before the joint", near(middle.movieTime(ofEditedTime: 2.5), 3.5))
        expect("movie time clamped", near(middle.movieTime(ofEditedTime: 50), 9))

        // Overlapping cuts merged, a cut at either end folded, a short one dropped.
        let overlapping = montage(0, nil, [(4, 6), (3, 5), (6, 6.05), (0, 0.5), (8, 12), (7, 7.05)], 1)
            .normalized(duration: 10)
        expect("overlapping start", near(overlapping?.start, 0.5))
        expect("overlapping end", near(overlapping?.end, 8))
        expect("overlapping cuts", overlapping?.cuts.count == 1 && near(overlapping?.cuts.first?.from, 3)
            && near(overlapping?.cuts.first?.to, 6.05))
        expect("overlapping duration", near(overlapping?.timeline(duration: 10).duration, 4.45))

        // Speeds.
        let slow = montage(0, nil, [], 0.5).timeline(duration: 10)
        expect("speed 0.5 duration", near(slow.duration, 20))
        expect("speed 0.5 edited time", near(slow.editedTime(ofMovieTime: 5), 10))
        expect("speed 0.5 movie time", near(slow.movieTime(ofEditedTime: 10), 5))
        let fast = montage(0, nil, [(2, 4)], 4).timeline(duration: 10)
        expect("speed 4 duration", near(fast.duration, 2))
        expect("speed 4 edited time", near(fast.editedTime(ofMovieTime: 6), 1))
        expect("speed 4 movie time", near(fast.movieTime(ofEditedTime: 1), 6))
        expect("speed snapped", montage(0, nil, [], 3.9).normalized(duration: 10)?.speed == 4)

        // A montage keeping too little is refused.
        expect("too short refused", montage(5, 5.1, [], 1).normalized(duration: 10) == nil)
        expect("too short after cuts refused", montage(0, 0.4, [(0.1, 0.35)], 1).normalized(duration: 10) == nil)
        expect("all cut refused", montage(0, nil, [(0, 10)], 1).normalized(duration: 10) == nil)

        // montage.json read by an older or newer version.
        let partial = try? JSONDecoder().decode(AnimationMontage.self, from: Data(#"{"start":1}"#.utf8))
        expect("missing keys take their default", partial.map { $0.start == 1 && $0.speed == 1 && $0.cuts.isEmpty } == true)
        // A reversed cut in the file, as `montage(for:)` reads it: normalized into 4...6.
        let reversed = (try? JSONDecoder().decode(AnimationMontage.self,
                                                  from: Data(#"{"cuts":[{"from":6,"to":4}]}"#.utf8)))?
            .normalized(duration: 10)
        expect("reversed cut in the file", reversed?.cuts.count == 1
            && near(reversed?.cuts.first?.from, 4) && near(reversed?.cuts.first?.to, 6))
        let edited = montage(1, 9, [(4, 5)], 2)
        let roundTrip = (try? JSONEncoder().encode(edited)).flatMap { try? JSONDecoder().decode(AnimationMontage.self, from: $0) }
        expect("round trip", roundTrip == edited)
        return (passed, failed)
    }
}

/// A minimal main menu. The app shows no menu bar of its own, but without
/// these items ⌘C / ⌘V / ⌘A don't work in text fields and ⌘W doesn't close
/// the settings window.
enum MainMenu {
    static func make(target: AppDelegate) -> NSMenu {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Multitool")
        let settings = NSMenuItem(title: "Réglages…", action: #selector(AppDelegate.openSettingsFromMenu(_:)), keyEquivalent: ",")
        settings.target = target
        appMenu.addItem(settings)
        let updates = NSMenuItem(title: "Rechercher les mises à jour…", action: #selector(AppDelegate.checkForUpdatesFromMenu(_:)), keyEquivalent: "")
        updates.target = target
        appMenu.addItem(updates)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quitter Multitool", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Édition")
        edit.addItem(withTitle: "Annuler", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Rétablir", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Couper", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copier", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Coller", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Tout sélectionner", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let window = NSMenu(title: "Fenêtre")
        window.addItem(withTitle: "Fermer", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: "Placer dans le Dock", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = window
        main.addItem(windowItem)

        return main
    }
}
