import AppKit

/// The witness: a small floating window that shows what the participants see while the
/// scene is tucked behind the other windows. It gets the scene's frames, centered the same
/// way. A non-activating panel: a click on it never makes Multitool the active app, which
/// would move the focus the focus share follows. Kept out of the screen captures
/// (`sharingType = .none`, measured on macOS 27.2: absent from ScreenCaptureKit's images,
/// still listed by `SCShareableContent`). The share filters keep it out on their own too.
@MainActor
final class WitnessWindow: NSPanel {
    static let width: CGFloat = 320
    static let heights: ClosedRange<CGFloat> = 90...240
    /// From the screen's visible edges, for the default place.
    private static let margin: CGFloat = 20

    /// A click without a drag.
    var onClick: (() -> Void)?
    private let imageLayer = CALayer()

    init(imagePixels: CGSize, on screen: NSScreen?) {
        let size = Self.size(for: imagePixels)
        let origin = Self.origin(size: size, screen: screen, kept: Settings.shared.regionShareWitnessOrigin)
        super.init(contentRect: NSRect(origin: origin, size: size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        hasShadow = true
        sharingType = .none
        backgroundColor = .black

        let view = WitnessView(frame: NSRect(origin: .zero, size: size))
        view.wantsLayer = true
        let container = CALayer()
        container.backgroundColor = NSColor.black.cgColor
        container.masksToBounds = true
        view.layer = container
        imageLayer.contentsGravity = .resizeAspect
        imageLayer.frame = container.bounds
        imageLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        container.addSublayer(imageLayer)
        view.onClick = { [weak self] in self?.onClick?() }
        view.onMoved = { origin in Settings.shared.regionShareWitnessOrigin = origin }
        contentView = view
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// The scene's frame: same surface, same part of it.
    func show(_ surface: IOSurface, contentsRect: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = surface
        imageLayer.contentsRect = contentsRect
        CATransaction.commit()
    }

    /// A new image size: the height follows its proportion, the bottom left corner stays.
    func fit(imagePixels: CGSize) {
        let size = Self.size(for: imagePixels)
        guard frame.size != size else { return }
        setFrame(NSRect(origin: frame.origin, size: size), display: true)
    }

    /// 320 points wide, the height of the image's proportion within 90 to 240 points: the
    /// image is fitted on black beyond.
    static func size(for imagePixels: CGSize) -> NSSize {
        guard imagePixels.width > 0, imagePixels.height > 0 else { return NSSize(width: width, height: 180) }
        let height = (width * imagePixels.height / imagePixels.width).rounded()
        return NSSize(width: width, height: min(max(height, heights.lowerBound), heights.upperBound))
    }

    /// The place kept from the last move, or the bottom right corner of the scene's screen.
    /// A kept place whose center is on no connected screen falls back to the default.
    static func origin(size: NSSize, screen: NSScreen?, kept: CGPoint?) -> NSPoint {
        if let kept {
            let center = NSPoint(x: kept.x + size.width / 2, y: kept.y + size.height / 2)
            if NSScreen.screens.contains(where: { NSMouseInRect(center, $0.frame, false) }) { return kept }
        }
        guard let visible = (screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return .zero }
        return NSPoint(x: visible.maxX - size.width - margin, y: visible.minY + margin)
    }
}

/// Drags its window with the mouse. A click without a drag calls `onClick`, the end of a
/// drag hands the new place to `onMoved`.
private final class WitnessView: NSView {
    var onClick: (() -> Void)?
    var onMoved: ((NSPoint) -> Void)?
    /// Beyond it, in points, the press is a drag.
    private static let dragThreshold: CGFloat = 3
    private var pressed: (mouse: NSPoint, origin: NSPoint)?
    private var dragged = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        pressed = (NSEvent.mouseLocation, window.frame.origin)
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let pressed else { return }
        let mouse = NSEvent.mouseLocation
        let dx = mouse.x - pressed.mouse.x
        let dy = mouse.y - pressed.mouse.y
        if !dragged, hypot(dx, dy) < Self.dragThreshold { return }
        dragged = true
        window.setFrameOrigin(NSPoint(x: (pressed.origin.x + dx).rounded(), y: (pressed.origin.y + dy).rounded()))
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil; dragged = false }
        guard pressed != nil else { return }
        if dragged {
            if let origin = window?.frame.origin { onMoved?(origin) }
        } else {
            onClick?()
        }
    }
}
