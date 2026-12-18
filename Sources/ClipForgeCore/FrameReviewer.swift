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
        public init(severity: String, problem: String, fix: String) {
            self.severity = severity; self.problem = problem; self.fix = fix
        }
        /// Models leave fields out now and then; don't lose the whole review for it.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            severity = (try? c.decode(String.self, forKey: .severity)) ?? "medium"
            problem = (try? c.decode(String.self, forKey: .problem)) ?? ""
            fix = (try? c.decode(String.self, forKey: .fix)) ?? ""
        }
    }

    /// Share of the frame (0–1) spanned by everything that isn't background.
    public struct Coverage: Sendable {
        public var width: Double, height: Double
        public var area: Double { width * height }
    }

    /// Frames whose content spans less than this share of the frame are under-filled.
    public static let minimumCoverage = 0.3

    /// Measures the content's bounding box against the background colour
    /// (taken from the frame's corners).
    public static func coverage(_ image: CGImage) -> Coverage? {
        let w = min(image.width, 240), h = max(1, image.height * w / image.width)
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let at = { (x: Int, y: Int) in (Int(px[(y * w + x) * 4]), Int(px[(y * w + x) * 4 + 1]), Int(px[(y * w + x) * 4 + 2])) }
        let corners = [at(1, 1), at(w - 2, 1), at(1, h - 2), at(w - 2, h - 2)]
        let bg = (corners.map(\.0).reduce(0, +) / 4, corners.map(\.1).reduce(0, +) / 4, corners.map(\.2).reduce(0, +) / 4)
        var minX = w, maxX = -1, minY = h, maxY = -1
        for y in 0..<h { for x in 0..<w {
            let c = at(x, y)
            if abs(c.0 - bg.0) + abs(c.1 - bg.1) + abs(c.2 - bg.2) > 40 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        } }
        guard maxX >= minX, maxY >= minY else { return Coverage(width: 0, height: 0) }
        return Coverage(width: Double(maxX - minX + 1) / Double(w), height: Double(maxY - minY + 1) / Double(h))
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
        var client = ModelClient(endpoint, step: "Picture review")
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
            let cover = Self.coverage(frame)
            var prompt = "Frame from a \(project.aspect.shortLabel) video (\(project.format.width)×\(project.format.height)). Review it."
            if let cover {
                prompt += String(format: " Measured: the content spans %.0f%% of the frame's width and %.0f%% of its height. Fill is checked separately; judge clipping, safe zones, readability and clutter.",
                                 cover.width * 100, cover.height * 100)
            }
            let t0 = Date()
            let reply = try await client.complete(system: Self.instructions,
                                                  messages: [ChatMessage(.user, prompt, images: [.init(data: jpeg)])],
                                                  maxTokens: 1500, json: true)
            let seconds = Date().timeIntervalSince(t0)
            // Fill is measured, not judged: models disagree with themselves on it.
            var measured: [Issue] = []
            if let cover, cover.area < Self.minimumCoverage {
                measured.append(Issue(severity: "medium",
                    problem: String(format: "Under-filled: the content spans only %.0f%% × %.0f%% of the frame.", cover.width * 100, cover.height * 100),
                    fix: "Make the text or diagram larger so it fills more of the frame."))
            }
            if let json = extractJSONObject(reply), let data = json.data(using: .utf8),
               let parsed = try? JSONDecoder().decode(Reply.self, from: data) {
                let issues = measured + (parsed.issues ?? []).filter { !$0.problem.isEmpty }
                let modelOK = parsed.ok || !(parsed.issues ?? []).contains { $0.severity != "low" }
                results.append(SceneReview(sceneID: scene.id, ok: modelOK && measured.isEmpty, summary: parsed.summary ?? "",
                                           issues: issues, seconds: seconds))
            } else {
                if ProcessInfo.processInfo.environment["CLIPFORGE_DEBUG"] != nil { print("unparsed reply:\n\(reply)") }
                results.append(SceneReview(sceneID: scene.id, ok: false, summary: "The model's reply wasn't valid JSON.",
                                           issues: measured + [Issue(severity: "low", problem: String(reply.prefix(200)), fix: "")],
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
