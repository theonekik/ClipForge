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
        let overlayImage = request.sourceFrame(byTrackID: Self.overlayTrackID).map { fill(CIImage(cvPixelBuffer: $0), into: size) }
        // Punch-in zoom on the footage (graphics stay put), toward the face.
        if let zooms = instruction?.zooms {
            let k = zooms.scale(at: request.compositionTime.seconds)
            if k > 1.001 {
                let focus = CGPoint(x: size.width / 2, y: size.height * (1 - ZoomCurve.focusFromTop))
                let base = image.transformed(by: CGAffineTransform(translationX: -focus.x, y: -focus.y)
                    .concatenating(CGAffineTransform(scaleX: k, y: k))
                    .concatenating(CGAffineTransform(translationX: focus.x, y: focus.y)))
                image = base.cropped(to: extent)
            }
        }
        if let overlay = overlayImage { image = overlay.composited(over: image) }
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
    public let zooms: ZoomCurve

    public init(timeRange: CMTimeRange, baseTransform: CGAffineTransform, framing: Framing = .fill,
                zooms: ZoomCurve = ZoomCurve([])) {
        self.timeRange = timeRange
        baseOrientation = Self.orientation(of: baseTransform)
        self.framing = framing
        self.zooms = zooms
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

/// Punch-in zooms over time: each zoom beat cuts in quickly (0.12 s), holds,
/// and eases back out (0.2 s). Shared by the export and the live player.
public struct ZoomCurve: Sendable, Hashable {
    /// Zooms aim at a point this far down the frame (where a face usually is).
    public static let focusFromTop: Double = 0.4
    public let segments: [Segment]
    /// `ease`: "snap" (quick in, ease out), "cut" (hard cut in and out) or "slow" (push in across the whole beat).
    public struct Segment: Sendable, Hashable { public let start, end, scale: Double; public var ease = "snap" }

    public init(_ beats: [Beat]) {
        segments = beats.filter { $0.kind == .zoom }.map {
            Segment(start: $0.start, end: $0.end, scale: min(1.6, max(1.02, $0.params["scale"]?.number ?? 1.15)),
                    ease: $0.params["ease"]?.string ?? "snap")
        }
    }

    public func scale(at t: Double) -> Double {
        var k = 1.0
        for s in segments where t >= s.start && t <= s.end {
            let e: Double
            switch s.ease {
            case "cut": e = 1
            case "slow":
                let x = min(1, (t - s.start) / max(0.1, s.end - s.start))
                e = x * x * (3 - 2 * x)
            default:
                let into = min(1, (t - s.start) / 0.12), out = min(1, (s.end - t) / 0.2)
                let m = min(into, out); e = m * m * (3 - 2 * m)
            }
            k = max(k, 1 + (s.scale - 1) * e)
        }
        return k
    }
}
