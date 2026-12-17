import AVFoundation
import Vision

/// Finds where the speaker's head sits in talking-head footage, on device,
/// so graphics can keep clear of the face.
public enum FaceLocator {
    /// The typical (median) face box over a few sampled frames, widened for
    /// hair, ears and some movement, as [left, top, right, bottom] fractions of the
    /// upright frame. Nil when no face is found.
    public static func locate(_ url: URL, samples: Int = 8) async -> [Double]? {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration).seconds, duration > 0 else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity
        var boxes: [CGRect] = []
        for i in 0..<samples {
            let t = CMTime(seconds: duration * (Double(i) + 0.5) / Double(samples), preferredTimescale: 600)
            guard let image = try? await generator.image(at: t).image else { continue }
            let request = VNDetectFaceRectanglesRequest()
            try? VNImageRequestHandler(cgImage: image).perform([request])
            // The largest face is the speaker.
            guard let face = request.results?.max(by: { $0.boundingBox.width < $1.boundingBox.width }) else { continue }
            // Vision's origin is bottom-left; flip to top-left.
            let r = face.boundingBox
            let flipped = CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height)
            boxes.append(flipped)
        }
        guard !boxes.isEmpty else { return nil }
        // Median of each edge: a lean or a glance away doesn't stretch the box.
        let median = { (k: (CGRect) -> CGFloat) -> CGFloat in boxes.map(k).sorted()[boxes.count / 2] }
        let b = CGRect(x: median(\.minX), y: median(\.minY), width: median(\.maxX) - median(\.minX),
                       height: median(\.maxY) - median(\.minY))
        // Face rectangles cover brow to chin: add hair above and a little room
        // at the sides and chin. Graphics over the chest are fine.
        let l = max(0, b.minX - b.width * 0.12), r = min(1, b.maxX + b.width * 0.12)
        let t = max(0, b.minY - b.height * 0.3), btm = min(1, b.maxY + b.height * 0.05)
        return [l, t, r, btm].map { (Double($0) * 1000).rounded() / 1000 }
    }

    /// The face box in output-frame fractions, after the footage is filled or
    /// fitted (centred) into the output.
    public static func mapped(_ face: [Double], footage: Footage, output: CGSize, fits: Bool) -> [Double] {
        let fw = Double(footage.width), fh = Double(footage.height)
        let W = Double(output.width), H = Double(output.height)
        let s = fits ? min(W / fw, H / fh) : max(W / fw, H / fh)
        let ox = (W - fw * s) / 2, oy = (H - fh * s) / 2
        let x = { (f: Double) in min(1, max(0, (ox + f * fw * s) / W)) }
        let y = { (f: Double) in min(1, max(0, (oy + f * fh * s) / H)) }
        return [x(face[0]), y(face[1]), x(face[2]), y(face[3])]
    }
}
