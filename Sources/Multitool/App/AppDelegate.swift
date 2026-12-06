import AppKit
import SwiftUI
import Combine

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
        // (no Screen Recording permission needed, it is our own window).
        if let i = args.firstIndex(of: "--snapshot"), args.indices.contains(i + 1) {
            let path = args[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
                guard let view = NSApp.windows.first(where: { $0.isVisible && $0.level == .normal })?.contentView,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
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
    /// the dropped keys and the anomalies.
    private func refreshStatusButton() {
        guard let button = statusItem?.button else { return }
        if case .recording(let since) = CaptureRecorder.shared.state {
            button.image = NSImage(systemSymbolName: "stop.circle.fill",
                                   accessibilityDescription: "Arrêter l'enregistrement")
            button.contentTintColor = .systemRed
            let seconds = max(0, Int(Date().timeIntervalSince(since)))
            button.title = String(format: " %d:%02d", seconds / 60, seconds % 60)
            button.toolTip = "Arrêter l'enregistrement"
        } else {
            button.image = NSImage(systemSymbolName: "wrench.and.screwdriver",
                                   accessibilityDescription: "Multitool")
            button.contentTintColor = anomalyTitle != nil ? NSColor(Orbe.alerte) : nil
            button.title = droppedKeys > 0 ? " \(droppedKeys)" : ""
            button.toolTip = anomalyTitle ?? "Multitool"
        }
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
        // Never asks: the permission is the user's to give.
        guard CGPreflightScreenCaptureAccess() else {
            Log.screenshot.error("record demo: Screen Recording permission missing")
            return
        }
        guard let screen = NSScreen.screens.first else { return }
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
            return
        }
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        let movie = await recorder.stop()
        pattern.close()
        guard let movie, let item = await store.add(movie: movie) else {
            Log.screenshot.error("record demo: no movie added")
            return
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
        if let exportFolder { await export(item, movie: file, to: exportFolder) }
        CaptureWindowController.shared.show(selecting: item.id)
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
            let estimate = try await AnimationExporter.estimateGIFBytes(movie: movie, scale: item.scale,
                                                                        options: options)
            let estimateSeconds = Date().timeIntervalSince(start)
            start = Date()
            try await AnimationExporter.writeGIF(movie: movie, scale: item.scale, options: options, to: gif) { _ in }
            let gifSeconds = Date().timeIntervalSince(start)
            let actual = size(gif)
            let pixels = AnimationExporter.gifPixelSize(pixelWidth: item.pixelWidth, pixelHeight: item.pixelHeight,
                                                        scale: item.scale, options: options)
            let images = AnimationExporter.gifFrameCount(duration: duration)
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
    private static func peakMemory() -> Int {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return usage.ru_maxrss
    }

    /// A small borderless window over the region: a block of color crossing it.
    private final class PatternWindow: NSWindow {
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
