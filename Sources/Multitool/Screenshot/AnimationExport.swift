import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// The file an animation is exported to, chosen in the save panel.
enum AnimationFormat: String, CaseIterable { case mp4, gif }

/// Turns a recorded movie into what leaves the gallery.
enum AnimationExporter {
    /// A PNG of the movie at `min(1 s, duration / 2)`, `maxPixels` at most on its longer side.
    static func thumbnail(movie: URL, maxPixels: Int) async throws -> Data {
        let asset = AVURLAsset(url: movie)
        let duration = try await asset.load(.duration).seconds
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixels, height: maxPixels)
        // The exact time: the default tolerance falls back to the first key frame.
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let seconds = duration.isFinite ? max(0, min(1, duration / 2)) : 0
        let image = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw CaptureError.failed("PNG encoder unavailable") }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CaptureError.failed("PNG encoding failed") }
        return data as Data
    }
}
