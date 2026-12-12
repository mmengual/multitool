import AppKit
import ApplicationServices

/// « Partager des apps »: follows the focus among the chosen apps and asks the
/// controller for the window to show. An app activated outside the chosen ones changes
/// nothing: the last window shown stays, live (decision n° 1645).
/// Signals: the app activated (`NSWorkspace`), and for the active app when it is chosen,
/// its focused or main window changing (Accessibility). Without Accessibility the image
/// follows from app to app, not from window to window within an app.
/// Lives for one share: `stop` removes every observer, and nothing is called after it.
@MainActor
final class FocusTracker {
    enum Signal: Equatable {
        /// A chosen app became active, or its focused or main window changed.
        case app(pid_t)
        /// A chosen app quit: the window shown may be gone.
        case quit(pid_t)
    }

    /// `--share-demo`: trackers started and not stopped, and AX observers in place.
    private(set) static var live = 0
    private(set) static var liveAXObservers = 0

    private var apps: Set<String>
    private let onSignal: (Signal) -> Void
    private var workspaceObservers: [NSObjectProtocol] = []
    private var axObserver: AXObserver?
    private var axElement: AXUIElement?
    /// The app whose windows Accessibility reports, the active one when chosen.
    private(set) var observedPID: pid_t?
    private var started = false
    private var stopped = false

    private static let axNotifications = [kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification]

    init(apps: Set<String>, onSignal: @escaping (Signal) -> Void) {
        self.apps = apps
        self.onSignal = onSignal
    }

    func start() {
        guard !started, !stopped else { return }
        started = true
        Self.live += 1
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                     object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.activated(app) }
        })
        workspaceObservers.append(center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                                                     object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.terminated(app) }
        })
        // The share starts on the frontmost window of the chosen apps: only the
        // window changes of the active app remain to follow.
        if let front = NSWorkspace.shared.frontmostApplication, isChosen(front) {
            observe(front.processIdentifier)
        }
        Log.app.info("focus tracker started: \(self.workspaceObservers.count) workspace observers, Accessibility \(AXIsProcessTrusted() ? "granted" : "missing", privacy: .public), \(self.observedPID.map { "observing pid \($0)" } ?? "no chosen app active", privacy: .public)")
    }

    /// Removes every observer. Idempotent.
    func stop() {
        guard !stopped else { return }
        stopped = true
        let removed = workspaceObservers.count
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach(center.removeObserver)
        workspaceObservers = []
        stopObservingApp()
        if started { Self.live -= 1 }
        Log.app.info("focus tracker stopped: \(removed) workspace observers removed, trackers alive \(Self.live), AX observers \(Self.liveAXObservers)")
    }

    /// The list changed during the share. The app observed, removed from the list, is no
    /// longer observed. An app added and active is observed at once and its window asked.
    func update(apps new: Set<String>) {
        guard !stopped else { return }
        let added = new.subtracting(apps)
        apps = new
        if let pid = observedPID,
           NSRunningApplication(processIdentifier: pid).map({ !isChosen($0) }) ?? true {
            stopObservingApp()
        }
        guard started, let front = NSWorkspace.shared.frontmostApplication, isChosen(front),
              let bundleID = front.bundleIdentifier, added.contains(bundleID) else { return }
        observe(front.processIdentifier)
        onSignal(.app(front.processIdentifier))
    }

    private func isChosen(_ app: NSRunningApplication) -> Bool {
        guard let bundleID = app.bundleIdentifier else { return false }
        return apps.contains(bundleID) && app.processIdentifier != getpid()
    }

    private func activated(_ app: NSRunningApplication?) {
        guard !stopped, let app else { return }
        guard isChosen(app) else {
            // Decision n° 1645: the image stays, and the windows of a chosen app in the
            // background no longer matter until it is active again.
            stopObservingApp()
            return
        }
        observe(app.processIdentifier)
        onSignal(.app(app.processIdentifier))
    }

    private func terminated(_ app: NSRunningApplication?) {
        guard !stopped, let app else { return }
        if app.processIdentifier == observedPID { stopObservingApp() }
        if isChosen(app) { onSignal(.quit(app.processIdentifier)) }
    }

    /// Accessibility: the focused or main window of the active chosen app changed.
    fileprivate func windowChanged() {
        guard !stopped, let pid = observedPID else { return }
        onSignal(.app(pid))
    }

    /// Without Accessibility, nothing: the app-to-app following stays.
    private func observe(_ pid: pid_t) {
        guard pid != observedPID else { return }
        stopObservingApp()
        guard AXIsProcessTrusted() else { return }
        var observer: AXObserver?
        guard AXObserverCreate(pid, focusTrackerCallback, &observer) == .success, let observer else {
            Log.app.error("focus tracker: AX observer not created for pid \(pid)")
            return
        }
        let element = AXUIElementCreateApplication(pid)
        // Retained while the observer can call back: released in `stopObservingApp`.
        let refcon = Unmanaged.passRetained(self).toOpaque()
        var added = 0
        for name in Self.axNotifications where AXObserverAddNotification(observer, element, name as CFString, refcon) == .success {
            added += 1
        }
        guard added > 0 else {
            Unmanaged<FocusTracker>.fromOpaque(refcon).release()
            Log.app.error("focus tracker: no AX notification accepted by pid \(pid)")
            return
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        axObserver = observer
        axElement = element
        observedPID = pid
        Self.liveAXObservers += 1
        Log.app.info("focus tracker: AX observer added for pid \(pid), \(added) notifications")
    }

    private func stopObservingApp() {
        guard let observer = axObserver, let element = axElement, let pid = observedPID else {
            observedPID = nil
            return
        }
        for name in Self.axNotifications {
            AXObserverRemoveNotification(observer, element, name as CFString)
        }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        axObserver = nil
        axElement = nil
        observedPID = nil
        Self.liveAXObservers -= 1
        Unmanaged.passUnretained(self).release()
        Log.app.info("focus tracker: AX observer removed for pid \(pid)")
    }

    /// `--share-demo`: the handler of `NSWorkspace.didActivateApplicationNotification`,
    /// called without activating the app.
    func demoActivated(_ app: NSRunningApplication) { activated(app) }
}

/// Called on the main run loop, where the observer's source is.
private func focusTrackerCallback(_ observer: AXObserver, _ element: AXUIElement,
                                  _ notification: CFString, _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let tracker = Unmanaged<FocusTracker>.fromOpaque(refcon).takeUnretainedValue()
    MainActor.assumeIsolated { tracker.windowChanged() }
}
