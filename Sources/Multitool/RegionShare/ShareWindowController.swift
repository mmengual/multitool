import AppKit
import CoreMedia
import CoreVideo
import ScreenCaptureKit

/// The scene: the window Meet, Teams and Zoom share, picked in macOS's window picker.
/// Tests on macOS 27.2 (`probes/share-probe`): an invisible window can't be picked,
/// and a visible one kept out of Mission Control (`.stationary`, `.ignoresCycle`) isn't
/// shared. So the scene is a plain window: normal level, opaque, default collection
/// behavior. Parked at a screen edge with 60 points visible, it is still shared.
/// Its content is 1 point per image pixel at the scale of its screen: the visio app
/// receives the image at its own size. Frames are assigned to a CALayer as IOSurfaces.
@MainActor
final class ShareWindowController: NSObject, NSWindowDelegate {
    static let title = "Multitool — Scène"
    /// Left on screen when parked: the title bar and a strip of the image.
    private static let parkedVisible: CGFloat = 60

    private(set) var window: NSWindow?
    private var contentLayer: CALayer?
    /// The buffer whose IOSurface the layer shows. Retained while the layer holds the
    /// surface: once released, ScreenCaptureKit writes the next frames into it.
    private(set) var shownBuffer: CMSampleBuffer?
    private var imagePixels = CGSize.zero
    /// The screen of the shared region: the scene is centered on it and parked at its edges.
    private var home: NSScreen?
    /// Focus share: ScreenCaptureKit puts the window at the top left of the image, the
    /// scene shows that part only, centered on its black background.
    private var centersContent = false
    var onClose: (() -> Void)?
    /// At its parked place: a resize puts it back there.
    private var isParked = false
    /// Waits for the end of a drag to another screen before the resize.
    private var settling: Timer?
    private var isSettling = false
    /// A click on the witness window.
    var onWitnessClick: (() -> Void)?
    /// Open while the scene is tucked behind the other windows.
    private(set) var witness: WitnessWindow?
    var isTucked: Bool { witness != nil }
    private var activationObserver: NSObjectProtocol?

    /// `--share-demo`: images posted on the layer, and the size of the last one, and the
    /// times the tucked scene was sent back after Multitool became active.
    private(set) var posted = 0
    private(set) var lastImageSize = CGSize.zero
    private(set) var sentBackOnActivation = 0

    override init() {
        super.init()
        // Tested on macOS 27.2: when Multitool becomes active (popover, settings), its
        // windows come in front, the tucked scene too, about 12 ms after this
        // notification. Sent back from it, the scene never shows in front (window list
        // sampled every millisecond). From `willBecomeActive`, it comes in front anyway.
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isTucked, let w = self.window else { return }
                w.orderBack(nil)
                self.sentBackOnActivation += 1
            }
        }
    }

    /// Opens the scene in front, centered on `screen`. `centersContent`: focus share.
    func show(imagePixels: CGSize, on screen: NSScreen, centersContent: Bool = false) {
        close()
        self.imagePixels = imagePixels
        self.centersContent = centersContent
        home = screen
        let size = contentSize(scale: screen.backingScaleFactor)

        let w = SceneWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        w.title = Self.title
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.hidesOnDeactivate = false
        w.tabbingMode = .disallowed

        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.wantsLayer = true
        let layer = CALayer()
        layer.backgroundColor = NSColor.black.cgColor
        layer.contentsGravity = .resizeAspect
        layer.frame = container.bounds
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        container.layer = layer
        contentLayer = layer

        w.contentView = container
        window = w
        bringForward()
    }

    /// After a change of the image size: the scene keeps its top left corner, or its parked
    /// place. Tucked, it stays behind and the witness takes the new proportion.
    func resize(imagePixels: CGSize, parked: Bool) {
        self.imagePixels = imagePixels
        applyContentSize()
        if parked { park() }
        witness?.fit(imagePixels: imagePixels)
    }

    /// Behind the other windows, at its size and place: the visio app still captures it.
    /// The witness opens and shows the frames from now on, the last one at once.
    func tuck() {
        guard let w = window, witness == nil else { return }
        w.orderBack(nil)
        let witness = WitnessWindow(imagePixels: imagePixels, on: home ?? w.screen)
        witness.onClick = { [weak self] in self?.onWitnessClick?() }
        self.witness = witness
        if let buffer = shownBuffer { showOnWitness(buffer) }
        witness.orderFrontRegardless()
    }

    /// In front again at its place, not centered: the witness closes.
    func untuck() {
        guard let w = window, witness != nil else { return }
        closeWitness()
        w.orderFrontRegardless()
    }

    /// Centered on the region's screen, above the other windows.
    func bringForward() {
        guard let w = window, let screen = home ?? w.screen else { return }
        let visible = screen.visibleFrame
        let size = frameSize(of: w, on: screen)
        isParked = false
        let origin = NSPoint(x: (visible.midX - size.width / 2).rounded(),
                             y: min(visible.midY - size.height / 2, visible.maxY - size.height).rounded())
        w.setFrame(NSRect(origin: origin, size: size), display: true)
        w.orderFrontRegardless()
    }

    /// Against the first free edge of the region's screen (bottom, right, left), 60 points
    /// visible: an edge another screen touches would put the scene on that screen. Without
    /// a free edge, the scene stays in place behind the other windows.
    func park() {
        guard let w = window, let screen = home ?? w.screen else { return }
        isParked = true
        let others = NSScreen.screens.filter { $0 != screen }.map(\.frame)
        let frame = screen.frame
        let visible = screen.visibleFrame
        let size = frameSize(of: w, on: screen)
        let middleY = min(visible.midY - size.height / 2, visible.maxY - size.height)
        let origin: NSPoint
        if !others.contains(where: { abs($0.maxY - frame.minY) < 1 && $0.minX < frame.maxX && $0.maxX > frame.minX }) {
            origin = NSPoint(x: visible.midX - size.width / 2, y: visible.minY + Self.parkedVisible - size.height)
        } else if !others.contains(where: { abs($0.minX - frame.maxX) < 1 && $0.minY < frame.maxY && $0.maxY > frame.minY }) {
            origin = NSPoint(x: visible.maxX - Self.parkedVisible, y: middleY)
        } else if !others.contains(where: { abs($0.maxX - frame.minX) < 1 && $0.minY < frame.maxY && $0.maxY > frame.minY }) {
            origin = NSPoint(x: visible.minX + Self.parkedVisible - size.width, y: middleY)
        } else {
            w.orderBack(nil)
            return
        }
        w.setFrame(NSRect(origin: NSPoint(x: origin.x.rounded(), y: origin.y.rounded()), size: size), display: true)
    }

    /// Main thread only.
    func display(_ buffer: CMSampleBuffer) {
        guard let layer = contentLayer,
              let pixelBuffer = CMSampleBufferGetImageBuffer(buffer),
              let surface = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue()
        else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = surface
        if centersContent {
            // The content touches 2 opposite edges of the image: `resizeAspect` centers
            // it without scaling it again.
            layer.contentsRect = Self.contentPixels(of: buffer).map {
                Self.unitRect($0, in: CGSize(width: CVPixelBufferGetWidth(pixelBuffer),
                                             height: CVPixelBufferGetHeight(pixelBuffer)))
            } ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        CATransaction.commit()
        shownBuffer = buffer
        if witness != nil { showOnWitness(buffer) }
        posted += 1
        lastImageSize = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
    }

    func close() {
        window?.delegate = nil
        window?.close()
        reset()
    }

    func windowWillClose(_ notification: Notification) {
        reset()
        onClose?()
    }

    /// Moved to a screen of another scale: 1 point per image pixel again, once the mouse
    /// button is released. Never from here: the resize keeps the top left corner, so the
    /// window, smaller, could be back mostly on the screen it came from, whose scale made
    /// it resize again, from within this call, until the stack overflowed (0.15.0).
    func windowDidChangeBackingProperties(_ notification: Notification) {
        guard !isSettling, settling == nil else { return }
        // Dragged away from its parked place by hand: it stays where it is dropped.
        if NSEvent.pressedMouseButtons & 1 != 0 { isParked = false }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.settling === timer else { return timer.invalidate() }
                guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
                timer.invalidate()
                self.settling = nil
                self.settle()
            }
        }
        settling = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    /// The size for the screen the window is on now, and the window kept on that screen:
    /// its scale no longer changes. Parked, it goes back to its place on its own screen.
    /// On no screen, it comes back to the region's: seen with windows moved by code across
    /// 2 screens, which macOS 27.2 sometimes shifts by a whole screen.
    private func settle() {
        guard let w = window, let screen = (isParked ? home : w.screen) ?? home ?? NSScreen.main else { return }
        isSettling = true
        defer { isSettling = false }
        applyContentSize(on: screen)
        if isParked { park() }
        Log.app.info("share scene: screen of scale \(screen.backingScaleFactor), \(Int(w.frame.width))×\(Int(w.frame.height)) points, scale now \(w.backingScaleFactor)")
    }

    private func reset() {
        closeWitness()
        settling?.invalidate()
        settling = nil
        isParked = false
        window = nil
        contentLayer = nil
        shownBuffer = nil
        home = nil
        centersContent = false
    }

    /// The same surface and the same part of it as the scene.
    private func showOnWitness(_ buffer: CMSampleBuffer) {
        guard let witness, let layer = contentLayer,
              let pixelBuffer = CMSampleBufferGetImageBuffer(buffer),
              let surface = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue()
        else { return }
        witness.show(surface, contentsRect: layer.contentsRect)
    }

    private func closeWitness() {
        witness?.onClick = nil
        witness?.close()
        witness = nil
    }

    /// Where ScreenCaptureKit put the content in the frame, in pixels from the top left
    /// corner, within the frame. The frame info gives it in points: measured on macOS 27.2,
    /// a window of a Retina screen gives 860 × 540 with a scale factor of 2 for 1720 × 1080
    /// pixels of content. nil without that information.
    nonisolated static func contentPixels(of buffer: CMSampleBuffer) -> CGRect? {
        guard let pixels = CMSampleBufferGetImageBuffer(buffer),
              let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let info = attachments.first,
              let rect = (info[.contentRect] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) })
        else { return nil }
        let scale = (info[.scaleFactor] as? Double).map { CGFloat($0) } ?? 1
        let frame = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels))
        let content = CGRect(x: rect.minX * scale, y: rect.minY * scale,
                             width: rect.width * scale, height: rect.height * scale).integral.intersection(frame)
        return content.isNull || content.width < 1 || content.height < 1 ? nil : content
    }

    /// `content` (pixels from the top left corner) as a layer's unit rectangle, whose
    /// origin is at the bottom left.
    nonisolated static func unitRect(_ content: CGRect, in frame: CGSize) -> CGRect {
        CGRect(x: content.minX / frame.width, y: 1 - content.maxY / frame.height,
               width: content.width / frame.width, height: content.height / frame.height)
    }

    private func contentSize(scale: CGFloat) -> NSSize {
        NSSize(width: (imagePixels.width / scale).rounded(), height: (imagePixels.height / scale).rounded())
    }

    /// The window's size once on `screen`, which can have another scale than its current one.
    private func frameSize(of w: NSWindow, on screen: NSScreen) -> NSSize {
        w.frameRect(forContentRect: NSRect(origin: .zero, size: contentSize(scale: screen.backingScaleFactor))).size
    }

    /// `screen`: the window moved there, and stays within it, or over it when larger.
    private func applyContentSize(on screen: NSScreen? = nil) {
        guard let w = window else { return }
        let size = contentSize(scale: screen?.backingScaleFactor ?? w.backingScaleFactor)
        let current = w.contentRect(forFrameRect: w.frame)
        guard current.size != size || screen != nil else { return }
        // Top left corner kept: the title bar stays where it was.
        let content = NSRect(x: current.minX, y: current.maxY - size.height, width: size.width, height: size.height)
        var frame = w.frameRect(forContentRect: content)
        if let visible = screen?.visibleFrame { frame.origin = Self.origin(of: frame, within: visible) }
        w.setFrame(frame, display: true)
    }

    /// The nearest place inside `area`. Larger than it: centered across, title bar at the top.
    private static func origin(of frame: NSRect, within area: NSRect) -> NSPoint {
        let x = frame.width > area.width ? area.midX - frame.width / 2
            : min(max(frame.minX, area.minX), area.maxX - frame.width)
        let y = frame.height > area.height ? area.maxY - frame.height
            : min(max(frame.minY, area.minY), area.maxY - frame.height)
        return NSPoint(x: x.rounded(), y: y.rounded())
    }
}

/// Not pulled back into the screen: a parked scene is mostly off-screen.
private final class SceneWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    /// Never the key window: when the key one closes (the capture selector, a popover),
    /// AppKit picks the next that can be and puts it in front of every app. The scene,
    /// even tucked, then covered what was about to be captured (0.15.1, macOS 27.2).
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
