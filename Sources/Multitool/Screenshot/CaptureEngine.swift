import AppKit
import ScreenCaptureKit

enum CaptureError: Error { case noPermission, noDisplay, cancelled, failed(String) }

/// Takes one still image of a display through ScreenCaptureKit (macOS 14+).
@MainActor
enum CaptureEngine {
    /// The screen under the pointer, or the main screen.
    static func targetScreen() -> NSScreen {
        let pointer = NSEvent.mouseLocation
        // NSMouseInRect counts the top edge in, where `contains` would miss it.
        return NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) }
            ?? NSScreen.main ?? NSScreen.screens[0]
    }

    /// True when Screen Recording is granted. Otherwise asks macOS for it and
    /// opens the Privacy pane, so the user sees where to switch it on.
    static func ensurePermission() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        CGRequestScreenCaptureAccess()
        Permissions.openScreenRecordingSettings()
        return false
    }

    /// `region` is in display-local top-left points, nil = the whole display.
    /// `excluding`: window numbers of Multitool windows to leave out of the image.
    static func capture(screen: NSScreen, region: CGRect?, excluding: [CGWindowID]) async throws -> CGImage {
        guard ensurePermission() else { throw CaptureError.noPermission }
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else { throw CaptureError.noDisplay }
        let displayID = CGDirectDisplayID(number.uint32Value)

        // Off-screen windows too: the captures window is only ordered out during
        // a capture, and must stay excluded if the window server still draws it.
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            throw CaptureError.failed(error.localizedDescription)
        }
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw CaptureError.noDisplay
        }
        let excluded = content.windows.filter { excluding.contains($0.windowID) }
        // Windows only, not the whole app: Multitool's menu bar icon stays in the image.
        let filter = SCContentFilter(display: display, excludingWindows: excluded)

        let scale = screen.backingScaleFactor
        let bounds = CGRect(origin: .zero, size: screen.frame.size)
        let rect = region.map { pixelAligned($0, scale: scale).intersection(bounds) } ?? bounds
        guard !rect.isNull, rect.width > 0, rect.height > 0 else { throw CaptureError.cancelled }

        let configuration = SCStreamConfiguration()
        configuration.sourceRect = rect
        configuration.width = Int((rect.width * scale).rounded())
        configuration.height = Int((rect.height * scale).rounded())
        configuration.showsCursor = false
        configuration.captureResolution = .best

        do {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        } catch {
            throw CaptureError.failed(error.localizedDescription)
        }
    }

    /// Snaps the rect outward to whole pixels, so the image isn't resampled.
    private static func pixelAligned(_ rect: CGRect, scale: CGFloat) -> CGRect {
        let minX = (rect.minX * scale).rounded(.down) / scale
        let minY = (rect.minY * scale).rounded(.down) / scale
        let maxX = (rect.maxX * scale).rounded(.up) / scale
        let maxY = (rect.maxY * scale).rounded(.up) / scale
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}
