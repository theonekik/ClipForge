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
        let instruction = request.videoCompositionInstruction as? OverlayInstruction
        if let base = request.sourceFrame(byTrackID: Self.baseTrackID) {
            let upright = CIImage(cvPixelBuffer: base).oriented(instruction?.baseOrientation ?? .up)
            if instruction?.framing.fits(footage: upright.extent.size, output: size) == true {
                // Whole picture centred over a blurred, darkened fill of itself.
                let backdrop = fill(upright, into: size)
                    .clampedToExtent()
                    .applyingGaussianBlur(sigma: size.height / 40)
                    .applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: -0.12, kCIInputSaturationKey: 0.9])
                    .cropped(to: extent)
                image = place(upright, into: size, scale: min(size.width / upright.extent.width,
                                                               size.height / upright.extent.height))
                    .composited(over: backdrop.composited(over: image))
            } else {
                image = fill(upright, into: size).composited(over: image)
            }
        }
        if let overlay = request.sourceFrame(byTrackID: Self.overlayTrackID) {
            image = fill(CIImage(cvPixelBuffer: overlay), into: size).composited(over: image)
        }
        context.render(image.cropped(to: extent), to: output)
        request.finish(withComposedVideoFrame: output)
    }

    /// Aspect-fill a frame into the output size, centred.
    private func fill(_ image: CIImage, into size: CGSize) -> CIImage {
        place(image, into: size, scale: max(size.width / image.extent.width, size.height / image.extent.height))
    }

    private func place(_ image: CIImage, into size: CGSize, scale s: CGFloat) -> CIImage {
        let scaled = image.transformed(by: CGAffineTransform(scaleX: s, y: s))
        return scaled.transformed(by: CGAffineTransform(
            translationX: (size.width - scaled.extent.width) / 2 - scaled.extent.minX,
            y: (size.height - scaled.extent.height) / 2 - scaled.extent.minY))
    }
}

/// Instruction for OverlayCompositor: the time range, and how the footage is
/// rotated (phones record sideways and flag the rotation).
public final class OverlayInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    public let timeRange: CMTimeRange
    public let enablePostProcessing = false
    public let containsTweening = true
    public let requiredSourceTrackIDs: [NSValue]? = [
        NSNumber(value: OverlayCompositor.baseTrackID), NSNumber(value: OverlayCompositor.overlayTrackID),
    ]
    public let passthroughTrackID = kCMPersistentTrackID_Invalid
    public let baseOrientation: CGImagePropertyOrientation
    public let framing: Framing

    public init(timeRange: CMTimeRange, baseTransform: CGAffineTransform, framing: Framing = .fill) {
        self.timeRange = timeRange
        baseOrientation = Self.orientation(of: baseTransform)
        self.framing = framing
    }

    static func orientation(of t: CGAffineTransform) -> CGImagePropertyOrientation {
        switch (t.a.rounded(), t.b.rounded(), t.c.rounded(), t.d.rounded()) {
        case (0, 1, -1, 0): .right
        case (0, -1, 1, 0): .left
        case (-1, 0, 0, -1): .down
        default: .up
        }
    }
}
