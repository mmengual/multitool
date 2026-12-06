import AppKit
import SwiftUI

/// Multitool lives in the menu bar (`.accessory`: no Dock icon, no menu bar of
/// its own). While one of its big windows is open (monitor, settings, captures), it acts
/// as a regular app instead: icon in the Dock and in ⌘Tab, its main menu in the
/// menu bar, and it takes focus like any app. When the last of these windows
/// closes, it goes back to `.accessory`.
@MainActor
enum DockPresence {
    enum Window: Hashable { case monitor, settings, captures }

    private static var open: Set<Window> = []

    static func windowOpened(_ window: Window) {
        open.insert(window)
        if NSApp.activationPolicy() != .regular {
            NSApp.applicationIconImage = icon
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    static func windowClosed(_ window: Window) {
        open.remove(window)
        guard open.isEmpty, NSApp.activationPolicy() != .accessory else { return }
        // Wait for the window to be gone: switching policy while AppKit still
        // closes it can leave a ghost Dock icon.
        DispatchQueue.main.async {
            guard open.isEmpty else { return }
            NSApp.setActivationPolicy(.accessory)
        }
    }

    /// The app has no .icns: the Dock icon is drawn once, the menu bar glyph
    /// on Orbe's dark background, in the app's accent.
    private static let icon: NSImage = {
        let size = NSSize(width: 512, height: 512)
        return NSImage(size: size, flipped: false) { rect in
            // Apple's icon grid: the shape fills 824/1024 of the canvas.
            let inset = rect.width * 100 / 1024
            let shape = rect.insetBy(dx: inset, dy: inset)
            let path = NSBezierPath(roundedRect: shape, xRadius: shape.width * 0.225, yRadius: shape.width * 0.225)
            NSColor(Orbe.fond).setFill()
            path.fill()
            NSColor(Orbe.filetFort).setStroke()
            path.lineWidth = 6
            path.stroke()

            let configuration = NSImage.SymbolConfiguration(pointSize: shape.width * 0.42, weight: .medium)
                .applying(.init(paletteColors: [NSColor(Orbe.accent)]))
            if let symbol = NSImage(systemSymbolName: "wrench.and.screwdriver", accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration) {
                let symbolSize = symbol.size
                let origin = NSPoint(x: shape.midX - symbolSize.width / 2, y: shape.midY - symbolSize.height / 2)
                symbol.draw(in: NSRect(origin: origin, size: symbolSize))
            }
            return true
        }
    }()
}
