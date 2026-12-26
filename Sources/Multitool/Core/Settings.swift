import Foundation
import Combine

enum MouseButton: Int, Equatable {
    case unset = 0
    case left = 1
    case right = 2
}

/// Every persisted preference of the app, one `UserDefaults` key per property.
final class Settings: ObservableObject {
    static let shared = Settings()
    private let defaults = UserDefaults.standard

    // MARK: Chatter Blocker

    @Published var thresholdMs: Int = 30 {
        didSet { defaults.set(thresholdMs, forKey: "thresholdMs") }
    }
    @Published var enabled: Bool = true {
        didSet { defaults.set(enabled, forKey: "enabled") }
    }
    @Published var pauseInGame: Bool = true {
        didSet { defaults.set(pauseInGame, forKey: "pauseInGame") }
    }

    // MARK: Window Mover

    @Published var windowMoverEnabled: Bool = true {
        didSet { defaults.set(windowMoverEnabled, forKey: "windowMoverEnabled") }
    }
    @Published var windowMoverModifiers: ModifierMask = [.cmd, .ctrl] {
        didSet { defaults.set(windowMoverModifiers.rawValue, forKey: "windowMoverModifiers") }
    }
    @Published var moveButton: MouseButton = .left {
        didSet { defaults.set(moveButton.rawValue, forKey: "moveButton") }
    }
    @Published var resizeButton: MouseButton = .right {
        didSet { defaults.set(resizeButton.rawValue, forKey: "resizeButton") }
    }

    // MARK: Key remap

    // MARK: Clipboard

    /// Background watch of the machine, to flag anomalies in the menu bar.
    @Published var monitorEnabled: Bool = true {
        didSet { defaults.set(monitorEnabled, forKey: "monitor.enabled") }
    }

    // MARK: Keep awake

    /// The Mac doesn't sleep by itself and its screen stays on. Kept across launches: an
    /// update of Multitool must not let the Mac sleep in the middle of a task.
    @Published var keepAwakeEnabled: Bool = false {
        didSet { defaults.set(keepAwakeEnabled, forKey: "keepAwake.enabled") }
    }

    // MARK: Menu Bar

    /// Shows the chevron that hides the icons on its left. Off by default.
    @Published var menuBarEnabled: Bool = false {
        didSet { defaults.set(menuBarEnabled, forKey: "menuBar.enabled") }
    }

    /// Zone chosen for an app's menu bar icon, by bundle ID: "hidden" or "masked".
    /// No entry: the icon stays in the bar.
    @Published var menuBarPlacements: [String: String] = [:] {
        didSet { defaults.set(menuBarPlacements, forKey: "menuBar.placements") }
    }
    /// Apps Multitool itself switched off in macOS's menu bar switches.
    @Published var menuBarSwitchedOff: [String] = [] {
        didSet { defaults.set(menuBarSwitchedOff, forKey: "menuBar.switchedOff") }
    }

    @Published var clipboardEnabled: Bool = true {
        didSet { defaults.set(clipboardEnabled, forKey: "clipboard.enabled") }
    }
    @Published var clipboardHotKey: KeyCombo? = KeyCombo.defaultClipboard {
        didSet { saveCodable(clipboardHotKey, forKey: "clipboard.hotKey") }
    }
    @Published var clipboardMaxItems: Int = 300 {
        didSet { defaults.set(clipboardMaxItems, forKey: "clipboard.maxItems") }
    }
    /// 0 = keep forever.
    @Published var clipboardRetentionDays: Int = 30 {
        didSet { defaults.set(clipboardRetentionDays, forKey: "clipboard.retentionDays") }
    }
    @Published var clipboardIgnoreSensitive: Bool = true {
        didSet { defaults.set(clipboardIgnoreSensitive, forKey: "clipboard.ignoreSensitive") }
    }
    @Published var clipboardCaptureImages: Bool = true {
        didSet { defaults.set(clipboardCaptureImages, forKey: "clipboard.captureImages") }
    }
    @Published var clipboardAutoPaste: Bool = true {
        didSet { defaults.set(clipboardAutoPaste, forKey: "clipboard.autoPaste") }
    }
    @Published var clipboardExcludedApps: [String] = Settings.defaultExcludedApps {
        didSet { defaults.set(clipboardExcludedApps, forKey: "clipboard.excludedApps") }
    }

    // MARK: Screenshots

    /// Off by default: an update must not take ⇧⌘3 from the capture tool already in place.
    @Published var screenshotEnabled: Bool = false {
        didSet { defaults.set(screenshotEnabled, forKey: "screenshot.enabled") }
    }
    @Published var screenshotFullScreenHotKey: KeyCombo? = KeyCombo.defaultScreenshotFullScreen {
        didSet { saveCodable(screenshotFullScreenHotKey, forKey: "screenshot.fullScreenHotKey") }
    }
    @Published var screenshotRegionHotKey: KeyCombo? = KeyCombo.defaultScreenshotRegion {
        didSet { saveCodable(screenshotRegionHotKey, forKey: "screenshot.regionHotKey") }
    }
    @Published var screenshotGalleryHotKey: KeyCombo? = KeyCombo.defaultScreenshotGallery {
        didSet { saveCodable(screenshotGalleryHotKey, forKey: "screenshot.galleryHotKey") }
    }
    /// Starts a region recording, and stops it.
    @Published var screenshotRecordHotKey: KeyCombo? = KeyCombo.defaultScreenshotRecord {
        didSet { saveCodable(screenshotRecordHotKey, forKey: "screenshot.recordHotKey") }
    }
    /// Format and GIF width last chosen when exporting an animation.
    @Published var screenshotAnimationFormat: AnimationFormat = .mp4 {
        didSet { defaults.set(screenshotAnimationFormat.rawValue, forKey: "screenshot.animationFormat") }
    }
    /// A fraction of the capture's width: 1, 0.66 or 0.5.
    @Published var screenshotGIFWidth: Double = 1 {
        didSet { defaults.set(screenshotGIFWidth, forKey: "screenshot.gifWidth") }
    }
    /// Seconds between 2 GIF images: 0.04, 0.08, 0.10 or 0.20.
    @Published var screenshotGIFFrameStep: Double = 0.08 {
        didSet { defaults.set(screenshotGIFFrameStep, forKey: "screenshot.gifFrameStep") }
    }
    /// 0 = keep forever.
    @Published var screenshotRetentionDays: Int = 30 {
        didSet { defaults.set(screenshotRetentionDays, forKey: "screenshot.retentionDays") }
    }
    /// 0 = no limit.
    @Published var screenshotMaxGigabytes: Int = 2 {
        didSet { defaults.set(screenshotMaxGigabytes, forKey: "screenshot.maxGigabytes") }
    }
    /// Annotation tool, color and weight last chosen in the captures window.
    /// The arrow first: annotating is the expected move after a capture.
    @Published var screenshotTool: String = "arrow" {
        didSet { defaults.set(screenshotTool, forKey: "screenshot.tool") }
    }
    @Published var screenshotAnnotationColor: String = "red" {
        didSet { defaults.set(screenshotAnnotationColor, forKey: "screenshot.annotationColor") }
    }
    /// 1 to 3.
    @Published var screenshotAnnotationWeight: Int = 2 {
        didSet { defaults.set(screenshotAnnotationWeight, forKey: "screenshot.annotationWeight") }
    }

    // MARK: Region share

    /// Images per second of the share: 15 or 30.
    @Published var regionShareFPS: Int = 15 {
        didSet { defaults.set(regionShareFPS, forKey: "regionShare.fps") }
    }
    /// Highest height of the shared image, in pixels: 1080, 1440, or 0 for the screen's resolution.
    @Published var regionShareMaxHeight: Int = 1080 {
        didSet { defaults.set(regionShareMaxHeight, forKey: "regionShare.maxHeight") }
    }
    /// On: the shared image holds only the windows of the checked apps, black when none
    /// has a window. Off: the whole region, whatever the list, which stays kept.
    @Published var regionShareAppsOnly: Bool = false {
        didSet { defaults.set(regionShareAppsOnly, forKey: "regionShare.appsOnly") }
    }
    /// Bundle IDs of the checked apps.
    @Published var regionShareApps: [String] = [] {
        didSet { defaults.set(regionShareApps, forKey: "regionShare.apps") }
    }
    /// Bundle IDs of the apps chosen the last time « Partager des apps » was used: checked
    /// again when the picker opens.
    @Published var regionShareFocusApps: [String] = [] {
        didSet { defaults.set(regionShareFocusApps, forKey: "regionShare.focusApps") }
    }
    /// Bottom left corner of the witness window, in screen points, where it was last
    /// dropped. nil: the bottom right corner of the scene's screen.
    @Published var regionShareWitnessOrigin: CGPoint? {
        didSet {
            if let p = regionShareWitnessOrigin {
                defaults.set([Double(p.x), Double(p.y)], forKey: "regionShare.witnessOrigin")
            } else {
                defaults.removeObject(forKey: "regionShare.witnessOrigin")
            }
        }
    }

    static let regionShareFPSChoices = [15, 30]
    static let regionShareMaxHeightChoices = [1080, 1440, 0]

    // Measured from the key's release: a bounce lands within a few tens of ms of it.
    static let thresholdRange: ClosedRange<Int> = 10...100
    static let defaultExcludedApps = [
        "com.apple.keychainaccess",
        "com.apple.Passwords",
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.bitwarden.desktop",
    ]

    private init() {
        Self.migrateFromStopChattering(into: defaults)
        Self.migrateThresholdToKeyUpMeasure(into: defaults)

        if let v = defaults.object(forKey: "thresholdMs") as? Int {
            thresholdMs = min(max(v, Self.thresholdRange.lowerBound), Self.thresholdRange.upperBound)
        }
        if let v = defaults.object(forKey: "enabled") as? Bool { enabled = v }
        if let v = defaults.object(forKey: "pauseInGame") as? Bool { pauseInGame = v }
        if let v = defaults.object(forKey: "windowMoverEnabled") as? Bool { windowMoverEnabled = v }
        if let v = defaults.object(forKey: "windowMoverModifiers") as? Int {
            windowMoverModifiers = ModifierMask(rawValue: v)
        }
        if let v = defaults.object(forKey: "moveButton") as? Int,
           let b = MouseButton(rawValue: v) { moveButton = b }
        if let v = defaults.object(forKey: "resizeButton") as? Int,
           let b = MouseButton(rawValue: v) { resizeButton = b }

        if let v = defaults.object(forKey: "monitor.enabled") as? Bool { monitorEnabled = v }
        if let v = defaults.object(forKey: "keepAwake.enabled") as? Bool { keepAwakeEnabled = v }
        if let v = defaults.object(forKey: "menuBar.enabled") as? Bool { menuBarEnabled = v }
        if let v = defaults.dictionary(forKey: "menuBar.placements") as? [String: String] { menuBarPlacements = v }
        if let v = defaults.stringArray(forKey: "menuBar.switchedOff") { menuBarSwitchedOff = v }
        if let v = defaults.object(forKey: "clipboard.enabled") as? Bool { clipboardEnabled = v }
        if defaults.object(forKey: "clipboard.hotKey") != nil {
            // A stored `null` means the user cleared the shortcut on purpose.
            clipboardHotKey = loadCodable(KeyCombo?.self, forKey: "clipboard.hotKey") ?? nil
        }
        if let v = defaults.object(forKey: "clipboard.maxItems") as? Int { clipboardMaxItems = max(10, v) }
        if let v = defaults.object(forKey: "clipboard.retentionDays") as? Int { clipboardRetentionDays = max(0, v) }
        if let v = defaults.object(forKey: "clipboard.ignoreSensitive") as? Bool { clipboardIgnoreSensitive = v }
        if let v = defaults.object(forKey: "clipboard.captureImages") as? Bool { clipboardCaptureImages = v }
        if let v = defaults.object(forKey: "clipboard.autoPaste") as? Bool { clipboardAutoPaste = v }
        if let v = defaults.object(forKey: "clipboard.excludedApps") as? [String] { clipboardExcludedApps = v }

        if let v = defaults.object(forKey: "screenshot.enabled") as? Bool { screenshotEnabled = v }
        // A stored `null` means the user cleared the shortcut on purpose.
        if defaults.object(forKey: "screenshot.fullScreenHotKey") != nil {
            screenshotFullScreenHotKey = loadCodable(KeyCombo?.self, forKey: "screenshot.fullScreenHotKey") ?? nil
        }
        if defaults.object(forKey: "screenshot.regionHotKey") != nil {
            screenshotRegionHotKey = loadCodable(KeyCombo?.self, forKey: "screenshot.regionHotKey") ?? nil
        }
        if defaults.object(forKey: "screenshot.galleryHotKey") != nil {
            screenshotGalleryHotKey = loadCodable(KeyCombo?.self, forKey: "screenshot.galleryHotKey") ?? nil
        }
        if defaults.object(forKey: "screenshot.recordHotKey") != nil {
            screenshotRecordHotKey = loadCodable(KeyCombo?.self, forKey: "screenshot.recordHotKey") ?? nil
        }
        if let v = defaults.string(forKey: "screenshot.animationFormat").flatMap(AnimationFormat.init(rawValue:)) {
            screenshotAnimationFormat = v
        }
        if let v = defaults.object(forKey: "screenshot.gifWidth") as? Double {
            // The nearest of the 3 widths the export offers.
            screenshotGIFWidth = AnimationExporter.gifWidthFractions.min { abs($0 - v) < abs($1 - v) } ?? 1
        }
        if let v = defaults.object(forKey: "screenshot.gifFrameStep") as? Double {
            // The nearest of the 4 steps the export offers.
            screenshotGIFFrameStep = AnimationExporter.gifFrameSteps.min { abs($0 - v) < abs($1 - v) } ?? 0.08
        }
        if let v = defaults.object(forKey: "screenshot.retentionDays") as? Int { screenshotRetentionDays = max(0, v) }
        if let v = defaults.object(forKey: "screenshot.maxGigabytes") as? Int { screenshotMaxGigabytes = max(0, v) }
        if let v = defaults.string(forKey: "screenshot.tool") { screenshotTool = v }
        if let v = defaults.string(forKey: "screenshot.annotationColor") { screenshotAnnotationColor = v }
        if let v = defaults.object(forKey: "screenshot.annotationWeight") as? Int {
            screenshotAnnotationWeight = min(max(v, 1), 3)
        }

        if let v = defaults.object(forKey: "regionShare.fps") as? Int, Self.regionShareFPSChoices.contains(v) {
            regionShareFPS = v
        }
        if let v = defaults.object(forKey: "regionShare.maxHeight") as? Int,
           Self.regionShareMaxHeightChoices.contains(v) {
            regionShareMaxHeight = v
        }
        if let stored = defaults.object(forKey: "regionShare.appsOnly") {
            if let v = stored as? Bool {
                regionShareAppsOnly = v
            } else {
                Log.app.error("settings: regionShare.appsOnly rejected, not a Bool")
            }
        }
        if let v = Self.bundleIDList(defaults, forKey: "regionShare.apps") { regionShareApps = v }
        if let v = Self.bundleIDList(defaults, forKey: "regionShare.focusApps") { regionShareFocusApps = v }
        if let stored = defaults.object(forKey: "regionShare.witnessOrigin") {
            if let v = stored as? [Double], v.count == 2, v.allSatisfy(\.isFinite) {
                regionShareWitnessOrigin = CGPoint(x: v[0], y: v[1])
            } else {
                Log.app.error("settings: regionShare.witnessOrigin rejected, not 2 numbers")
            }
        }
    }

    /// A stored list of bundle IDs, empty strings and duplicates removed, each rejection
    /// written to the log. nil when absent or not a list of strings.
    private static func bundleIDList(_ defaults: UserDefaults, forKey key: String) -> [String]? {
        guard let stored = defaults.object(forKey: key) else { return nil }
        guard let v = stored as? [String] else {
            Log.app.error("settings: \(key, privacy: .public) rejected, not a list of strings")
            return nil
        }
        var seen = Set<String>()
        let kept = v.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && seen.insert($0).inserted }
        if kept.count != v.count {
            Log.app.notice("settings: \(key, privacy: .public): \(v.count - kept.count) empty or duplicate value(s) rejected")
        }
        return kept
    }

    private func saveCodable<T: Encodable>(_ value: T, forKey key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }

    private func loadCodable<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    /// The app used to be called StopChattering (bundle id com.mmengual.stopchattering).
    /// Copy its preferences once so the rename doesn't reset the user's settings.
    private static func migrateFromStopChattering(into defaults: UserDefaults) {
        let doneKey = "migratedFromStopChattering"
        guard !defaults.bool(forKey: doneKey) else { return }
        defer { defaults.set(true, forKey: doneKey) }

        guard let old = UserDefaults(suiteName: "com.mmengual.stopchattering") else { return }
        let keys = ["thresholdMs", "enabled", "pauseInGame", "windowMoverEnabled",
                    "windowMoverModifiers", "moveButton", "resizeButton"]
        for key in keys where defaults.object(forKey: key) == nil {
            if let v = old.object(forKey: key) { defaults.set(v, forKey: key) }
        }
    }

    /// StopChattering measured the threshold from one press to the next, Multitool
    /// from the release to the next press. A value tuned for the old measure (often
    /// 80-100 ms) now eats fast double letters, so it goes back to the default once.
    private static func migrateThresholdToKeyUpMeasure(into defaults: UserDefaults) {
        let doneKey = "thresholdMeasuredFromKeyUp"
        guard !defaults.bool(forKey: doneKey) else { return }
        defer { defaults.set(true, forKey: doneKey) }

        if let v = defaults.object(forKey: "thresholdMs") as? Int, v > 50 {
            defaults.set(30, forKey: "thresholdMs")
            Log.app.info("threshold \(v) ms was tuned for the press-to-press measure: reset to 30 ms")
        }
    }
}
