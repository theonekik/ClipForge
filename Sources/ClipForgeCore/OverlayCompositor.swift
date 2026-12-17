import AVFoundation
import CoreImage

/// Video compositor that lays a transparent graphics track over footage with
/// Core Image. Track IDs follow a convention: `baseTrackID` is the footage,
/// `overlayTrackID` the graphics (ProRes 4444 with alpha).
public final class OverlayCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    public static let baseTrackID: CMPersistentTrackID = 1
    public static let overlayTrackID: CMPersistentTrackID = 2

    private let context = CIContext(options: [.cacheIntermediates: false])

    public let sourcePixelBufferAttributes: [String: any Sendable]? = [
        kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA],
    ]
    public let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA],
    ]

    public func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    public func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let output = request.renderContext.newPixelBuffer() else {
            request.finish(with: NSError(domain: "ClipForge", code: 1)); return
        }
        let size = request.renderContext.size
        let extent = CGRect(origin: .zero, size: size)
        var image = CIImage(color: .black).cropped(to: extent)
        if let base = request.sourceFrame(byTrackID: Self.baseTrackID) {
            image = fit(CIImage(cvPixelBuffer: base), into: size).composited(over: image)
        }
        if let overlay = request.sourceFrame(byTrackID: Self.overlayTrackID) {
            image = fit(CIImage(cvPixelBuffer: overlay), into: size).composited(over: image)
        }
        context.render(image.cropped(to: extent), to: output)
        request.finish(withComposedVideoFrame: output)
    }

    /// Aspect-fill a frame into the output size, centred.
    private func fit(_ image: CIImage, into size: CGSize) -> CIImage {
        let s = max(size.width / image.extent.width, size.height / image.extent.height)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: s, y: s))
        return scaled.transformed(by: CGAffineTransform(
            translationX: (size.width - scaled.extent.width) / 2 - scaled.extent.minX,
            y: (size.height - scaled.extent.height) / 2 - scaled.extent.minY))
    }
}
