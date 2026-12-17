import SwiftUI
import AppKit
import Combine
import CoreMedia
import CoreVideo
import VideoToolbox

/// SwiftUI-friendly preview of the share, in the popover and the settings pane.
/// `latest`: the scene's current frame, shown when the preview comes on screen: a still
/// source sends nothing new. `centersContent`: focus share, the window is centered as in
/// the scene.
struct SampleBufferPreviewView: NSViewRepresentable {
    let publisher: AnyPublisher<CMSampleBuffer, Never>
    let latest: () -> CMSampleBuffer?
    var centersContent = false

    func makeNSView(context: Context) -> PreviewNSView {
        PreviewNSView(publisher: publisher, latest: latest, centersContent: centersContent)
    }

    func updateNSView(_ nsView: PreviewNSView, context: Context) {
        nsView.centersContent = centersContent
    }
}

/// Never keeps a frame of the stream: it shows a small copy, made only while its window
/// is visible. The stream has a few buffers (`queueDepth`) and sends nothing, without any
/// error, once they are all held. Measured on macOS 27.2 with 3 buffers: a layer in a
/// closed popover or window, whose view lives on, keeps a frame it no longer draws, be it
/// an AVSampleBufferDisplayLayer or a CALayer showing the frame's IOSurface. 2 closed
/// previews froze the share until one was opened again.
final class PreviewNSView: NSView {
    /// Pixels: the settings preview is 220 points high.
    private static let maxSize = CGSize(width: 1600, height: 440)

    private let imageLayer = CALayer()
    private let latest: () -> CMSampleBuffer?
    private var cancellable: AnyCancellable?
    private var occlusionObserver: NSObjectProtocol?
    private var transfer: VTPixelTransferSession?
    private var pool: CVPixelBufferPool?
    private var poolSize = CGSize.zero
    /// The copy shown, retained while the layer shows its IOSurface.
    private var shown: CVPixelBuffer?
    var centersContent: Bool

    init(publisher: AnyPublisher<CMSampleBuffer, Never>, latest: @escaping () -> CMSampleBuffer?,
         centersContent: Bool) {
        self.latest = latest
        self.centersContent = centersContent
        super.init(frame: .zero)
        wantsLayer = true
        let container = CALayer()
        container.backgroundColor = NSColor.black.cgColor
        container.masksToBounds = true
        layer = container

        imageLayer.contentsGravity = .resizeAspect
        imageLayer.frame = bounds
        container.addSublayer(imageLayer)

        cancellable = publisher.sink { [weak self] buffer in self?.show(buffer) }
    }

    required init?(coder: NSCoder) { fatalError("not implemented") }

    deinit {
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        if let transfer { VTPixelTransferSessionInvalidate(transfer) }
    }

    private var isOnScreen: Bool {
        guard let window else { return false }
        return window.isVisible && window.occlusionState.contains(.visible)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = nil
        guard let window else { return }
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.showLatest() }
        }
        showLatest()
    }

    private func showLatest() {
        if let buffer = latest() { show(buffer) }
    }

    private func show(_ buffer: CMSampleBuffer) {
        guard isOnScreen, let pixels = CMSampleBufferGetImageBuffer(buffer), let copy = smallCopy(of: pixels),
              let surface = CVPixelBufferGetIOSurface(copy)?.takeUnretainedValue() else { return }
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = surface
        imageLayer.contentsRect = !centersContent ? whole : ShareWindowController.contentPixels(of: buffer).map {
            ShareWindowController.unitRect($0, in: CGSize(width: CVPixelBufferGetWidth(pixels),
                                                          height: CVPixelBufferGetHeight(pixels)))
        } ?? whole
        CATransaction.commit()
        shown = copy
    }

    /// The frame scaled down in a buffer of the preview's own.
    private func smallCopy(of pixels: CVPixelBuffer) -> CVPixelBuffer? {
        let width = CGFloat(CVPixelBufferGetWidth(pixels)), height = CGFloat(CVPixelBufferGetHeight(pixels))
        guard width >= 1, height >= 1 else { return nil }
        let fit = min(1, Self.maxSize.width / width, Self.maxSize.height / height)
        let size = CGSize(width: max(1, (width * fit).rounded()), height: max(1, (height * fit).rounded()))
        if pool == nil || poolSize != size {
            let attributes: [CFString: Any] = [kCVPixelBufferWidthKey: Int(size.width),
                                               kCVPixelBufferHeightKey: Int(size.height),
                                               kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                                               kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()]
            pool = nil
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
            poolSize = size
        }
        if transfer == nil { VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer) }
        var copy: CVPixelBuffer?
        guard let pool, let transfer,
              CVPixelBufferPoolCreatePixelBuffer(nil, pool, &copy) == kCVReturnSuccess, let copy,
              VTPixelTransferSessionTransferImage(transfer, from: pixels, to: copy) == noErr else { return nil }
        return copy
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = bounds
        CATransaction.commit()
    }
}
