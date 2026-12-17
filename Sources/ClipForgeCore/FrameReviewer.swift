import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The skills' frame QA, done by whichever vision model Settings routes the
/// vision task to: each scene's settled frame is rendered, scaled down and
/// checked against the layout rules.
@MainActor
public final class FrameReviewer {
    public struct Issue: Codable, Hashable, Sendable {
        public var severity: String
        public var problem: String
        public var fix: String
    }

    public struct SceneReview: Codable, Hashable, Sendable {
        public var sceneID: UUID
        public var ok: Bool
        public var summary: String
        public var issues: [Issue]
        public var seconds: Double
    }

    public static let instructions = """
    You review single frames of explainer videos before they are published.
    Check the frame against these rules:
    - No text is cut off, clipped by the frame edge, or overlapping other text or shapes.
    - Nothing important sits in the platform UI zones: for 9:16 the top 12% and bottom 18% of the frame; otherwise the outer 5%.
    - The content fills the frame. A small diagram or headline in a mostly empty frame is a problem.
    - Text is readable on a phone: large enough and with strong contrast against the background.
    - One idea per frame; no clutter.
    Judge only what you can see. Reply with JSON only, in this shape:
    {"ok": true or false, "summary": "one sentence describing the frame", "issues": [{"severity": "high" | "medium" | "low", "problem": "...", "fix": "..."}]}
    "ok" is false only for high or medium issues. Use an empty issues list when the frame is fine.
    """

    private let catalog: TemplateCatalog
    private let profile: ModelProfile

    public init(catalog: TemplateCatalog, profile: ModelProfile) {
        self.catalog = catalog; self.profile = profile
    }

    public func review(_ project: Project, scenes ids: Set<UUID>? = nil,
                       progress: @MainActor (Int, Int) -> Void = { _, _ in }) async throws -> [SceneReview] {
        guard let endpoint = profile.endpoint else { throw ModelError.shape("bad server address for \(profile.name)") }
        guard profile.vision else { throw ModelError.shape("\(profile.name) is not marked as a vision model") }
        var client = ModelClient(endpoint)
        client.jsonMode = false   // some providers refuse JSON mode with images; the parser copes
        let renderer = TemplateRenderer(format: project.format)
        let scenes = project.scenes.filter { ids?.contains($0.id) ?? true }
        var results: [SceneReview] = []
        for (n, scene) in scenes.enumerated() {
            try Task.checkCancellation()
            progress(n, scenes.count)
            let params = project.effectiveParams(for: scene, manifest: catalog.manifest(scene.template))
            let duration = try await renderer.load(template: catalog.entry(scene.template), root: catalog.root,
                                                   params: params.mapValues(\.foundation), transparent: false)
            let frame = try await renderer.frame(at: max(0, duration - 0.3))
            guard let jpeg = Self.jpeg(frame, maxSide: 768) else { continue }
            let prompt = "Frame from a \(project.aspect.shortLabel) video (\(project.format.width)×\(project.format.height)). Review it."
            let t0 = Date()
            let reply = try await client.complete(system: Self.instructions,
                                                  messages: [ChatMessage(.user, prompt, images: [.init(data: jpeg)])],
                                                  maxTokens: 600, json: true)
            let seconds = Date().timeIntervalSince(t0)
            if let json = extractJSONObject(reply), let data = json.data(using: .utf8),
               let parsed = try? JSONDecoder().decode(Reply.self, from: data) {
                results.append(SceneReview(sceneID: scene.id, ok: parsed.ok, summary: parsed.summary ?? "",
                                           issues: parsed.issues ?? [], seconds: seconds))
            } else {
                results.append(SceneReview(sceneID: scene.id, ok: false, summary: "The model's reply wasn't valid JSON.",
                                           issues: [Issue(severity: "low", problem: String(reply.prefix(200)), fix: "")],
                                           seconds: seconds))
            }
        }
        progress(scenes.count, scenes.count)
        return results
    }

    private struct Reply: Decodable {
        var ok: Bool
        var summary: String?
        var issues: [Issue]?
    }

    /// Scales a frame so its long side is `maxSide` and encodes it as JPEG.
    /// Vision models see small images just as well and answer far faster.
    public static func jpeg(_ image: CGImage, maxSide: Int) -> Data? {
        let scale = min(1, Double(maxSide) / Double(max(image.width, image.height)))
        let w = Int(Double(image.width) * scale), h = Int(Double(image.height) * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let scaled = ctx.makeImage() else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, scaled, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}
