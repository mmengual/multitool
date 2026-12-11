import SwiftUI
import AppKit
import AVFoundation
import Combine
import CoreMedia

/// SwiftUI-friendly preview that renders frames from a Combine publisher into
/// an AVSampleBufferDisplayLayer. Used inside the popover for the live region
/// preview; the share window uses a different rendering path (IOSurface
/// assignment to a plain CALayer) for capture-app compatibility.
/// `centersContent`: focus share, the window is centered as in the scene.
struct SampleBufferPreviewView: NSViewRepresentable {
    let publisher: AnyPublisher<CMSampleBuffer, Never>
    var centersContent = false

    func makeNSView(context: Context) -> PreviewNSView {
        PreviewNSView(publisher: publisher, centersContent: centersContent)
    }

    func updateNSView(_ nsView: PreviewNSView, context: Context) {
        nsView.centersContent = centersContent
    }
}

final class PreviewNSView: NSView {
    private let displayLayer = AVSampleBufferDisplayLayer()
    private var cancellable: AnyCancellable?
    var centersContent: Bool {
        didSet { if centersContent != oldValue { content = nil } }
    }
    /// Focus share: where the window is in the frame (pixels from the top left), and the frame size.
    private var content: (rect: CGRect, frame: CGSize)? {
        didSet { if content?.rect != oldValue?.rect || content?.frame != oldValue?.frame { needsLayout = true } }
    }

    init(publisher: AnyPublisher<CMSampleBuffer, Never>, centersContent: Bool) {
        self.centersContent = centersContent
        super.init(frame: .zero)
        wantsLayer = true
        let container = CALayer()
        container.backgroundColor = NSColor.black.cgColor
        container.masksToBounds = true
        layer = container

        displayLayer.videoGravity = .resizeAspect
        displayLayer.frame = bounds
        container.addSublayer(displayLayer)

        cancellable = publisher.sink { [weak self] buffer in
            guard let self = self else { return }
            if self.centersContent, let pixels = CMSampleBufferGetImageBuffer(buffer) {
                self.content = ShareWindowController.contentPixels(of: buffer).map {
                    ($0, CGSize(width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels)))
                }
            }
            if self.displayLayer.status == .failed { self.displayLayer.flush() }
            if self.displayLayer.isReadyForMoreMediaData {
                self.displayLayer.enqueue(buffer)
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("not implemented") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let content, content.rect.width > 0, content.rect.height > 0 else {
            displayLayer.frame = bounds
            return
        }
        // The whole frame scaled so its content fits the view, the content's center on
        // the view's center. The layer's origin is at the bottom left.
        let scale = min(bounds.width / content.rect.width, bounds.height / content.rect.height)
        let size = CGSize(width: content.frame.width * scale, height: content.frame.height * scale)
        let center = CGPoint(x: content.rect.midX * scale, y: (content.frame.height - content.rect.midY) * scale)
        displayLayer.frame = CGRect(x: bounds.midX - center.x, y: bounds.midY - center.y,
                                    width: size.width, height: size.height)
    }
}
