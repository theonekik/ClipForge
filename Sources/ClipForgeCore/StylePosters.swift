import AVFoundation
import AppKit
import Foundation
import WebKit

/// Preview pictures for styles whose skill ships none (most skills are text
/// only). A model reads the style's guide and draws one typical frame as SVG,
/// which is rendered to a PNG in Studio's posters folder. Marked as a sketch,
/// not a frame of a built look.
public enum StylePosters {
    public static var folder: URL { Studio.root.appendingPathComponent("posters") }

    static func file(for id: String) -> URL {
        folder.appendingPathComponent(id.replacingOccurrences(of: "/", with: "__") + ".png")
    }

    /// The generated sketch for a style, if one was made.
    public static func sketch(for id: String) -> URL? {
        let f = file(for: id)
        return FileManager.default.fileExists(atPath: f.path) ? f : nil
    }

    /// Draws a sketch for each style that has no picture. Returns how many were made.
    @discardableResult
    public static func makeMissing(settings: AppSettings, status: @escaping @Sendable (String) async -> Void = { _ in }) async -> Int {
        let missing = Studio.styles().filter { $0.poster == nil }
        await status("\(missing.count) styles have no picture")
        guard !missing.isEmpty else { return 0 }
        let endpoint = (settings.model(for: .planning) ?? settings.model(for: .writing)).flatMap { $0.isReady ? $0.endpoint : nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var made = 0
        // Styles whose library ships example videos get a real frame from them.
        var rest: [Studio.Style] = []
        for s in missing {
            if let video = exampleVideo(for: s), let frame = await frame(of: video),
               let data = await MainActor.run(body: { NSBitmapImageRep(cgImage: frame).representation(using: .png, properties: [:]) }) {
                try? data.write(to: file(for: s.id), options: .atomic); made += 1
                await status("\(s.name): frame from its example video")
            } else { rest.append(s) }
        }
        // A few at a time: fast, but kind to the provider's rate limits.
        await withTaskGroup(of: Bool.self) { group in
            var queue = rest[...]
            func next() {
                guard let s = queue.popFirst() else { return }
                group.addTask {
                    if let endpoint, (try? await make(s, endpoint: endpoint)) != nil { return true }
                    // The model couldn't draw it: a plain name card, so the gallery has no blank tile.
                    guard let data = await MainActor.run(body: { nameCard(s) }) else { return false }
                    try? data.write(to: file(for: s.id), options: .atomic)
                    await status("\(s.name): name card")
                    return true
                }
            }
            for _ in 0..<4 { next() }
            for await ok in group {
                if ok { made += 1; await status("Made \(made) of \(missing.count) previews") }
                next()
            }
        }
        return made
    }

    static func make(_ style: Studio.Style, endpoint: ModelEndpoint) async throws -> URL {
        let guide = (try? String(contentsOf: style.guide, encoding: .utf8)) ?? style.summary
        let reply = try await ModelClient(endpoint, step: "Style previews").complete(
            system: "You are an illustrator who draws in SVG. Reply with one complete <svg> element and nothing else.",
            messages: [ChatMessage(.user, """
            Draw ONE typical frame of a video made in this style, as an SVG with viewBox="0 0 1280 720". \
            Show its characteristic look: palette, shapes, characters or objects, texture and typography as the guide describes. \
            Fill the whole frame (full background), use gradients and layered shapes for depth, at most 120 elements, \
            no external images or fonts, no text longer than 3 words.

            Style: \(style.name)
            \(style.summary)

            Guide (excerpt):
            \(guide.prefix(5000))
            """)], maxTokens: 9000)
        guard let start = reply.range(of: "<svg"), let end = reply.range(of: "</svg>", options: .backwards) else {
            throw StylePosterError.noSVG(String(reply.suffix(160)))
        }
        let svg = String(reply[start.lowerBound..<end.upperBound])
        let png = try await render(svg)
        let url = file(for: style.id)
        try png.write(to: url, options: .atomic)
        return url
    }

    /// A calm card with the style's name, tinted from its name, for styles nobody could draw.
    @MainActor static func nameCard(_ style: Studio.Style, width: Int = 960, height: Int = 540) -> Data? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let hue = CGFloat(abs(style.name.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) % 997 }) % 360) / 360
        let a = NSColor(hue: hue, saturation: 0.55, brightness: 0.42, alpha: 1)
        let b = NSColor(hue: (hue + 0.08).truncatingRemainder(dividingBy: 1), saturation: 0.65, brightness: 0.22, alpha: 1)
        NSGradient(starting: a, ending: b)?.draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: -35)
        let para = NSMutableParagraphStyle(); para.alignment = .center
        let title = NSAttributedString(string: style.name, attributes: [
            .font: NSFont.systemFont(ofSize: 64, weight: .heavy), .foregroundColor: NSColor.white, .paragraphStyle: para])
        let sub = NSAttributedString(string: "\(style.category) · build it in Studio to see it", attributes: [
            .font: NSFont.systemFont(ofSize: 24, weight: .medium), .foregroundColor: NSColor.white.withAlphaComponent(0.7), .paragraphStyle: para])
        title.draw(in: NSRect(x: 40, y: Double(height) / 2 - 20, width: Double(width) - 80, height: 160))
        sub.draw(in: NSRect(x: 40, y: Double(height) / 2 - 70, width: Double(width) - 80, height: 40))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    /// An example video the style's library ships (Muse has one per skill).
    static func exampleVideo(for style: Studio.Style) -> URL? {
        guard style.source == "muse-video-skills" else { return nil }
        let keys = ["asmr_video": "asmr", "color_pencil_video": "color-pencil", "hidup_video": "hidup",
                    "miniature_cooking_video": "miniature-cooking", "motion_graphics_video": "motion", "onthel_video": "onthel",
                    "roblox_video": "roblox-padat", "stickman_video": "stickman", "storybook_2d_flat_video": "storybook",
                    "tilt_shift_video": "tilt-shift"]
        guard let key = keys[style.folder.lastPathComponent] else { return nil }
        let dir = Studio.sources.appendingPathComponent("muse-video-skills/examples")
        let videos = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return videos.first { $0.lastPathComponent.hasPrefix(key) && $0.pathExtension == "mp4" }
    }

    static func frame(of video: URL) async -> CGImage? {
        let asset = AVURLAsset(url: video)
        guard let duration = try? await asset.load(.duration) else { return nil }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 960, height: 960)
        return try? await gen.image(at: CMTime(seconds: duration.seconds * 0.35, preferredTimescale: 600)).image
    }

    /// Draws the SVG with WebKit (it reads far more SVG than NSImage does).
    @MainActor static func render(_ svg: String, width: Int = 960, height: Int = 540) async throws -> Data {
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        let html = "<html><body style='margin:0;overflow:hidden;background:#eee'>"
            + svg.replacingOccurrences(of: "<svg", with: "<svg width='\(width)' height='\(height)' preserveAspectRatio='xMidYMid slice'", options: [], range: svg.range(of: "<svg"))
            + "</body></html>"
        let loaded = Loader()
        web.navigationDelegate = loaded
        web.loadHTMLString(html, baseURL: nil)
        try await loaded.wait()
        let config = WKSnapshotConfiguration()
        config.rect = CGRect(x: 0, y: 0, width: width, height: height)
        config.snapshotWidth = NSNumber(value: width)
        let image = try await web.takeSnapshot(configuration: config)
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let data = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        return data
    }

    @MainActor final class Loader: NSObject, WKNavigationDelegate {
        private var done: CheckedContinuation<Void, Error>?
        private var finished = false
        func wait() async throws {
            if finished { return }
            try await withCheckedThrowingContinuation { done = $0 }
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished = true; done?.resume(); done = nil }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finished = true; done?.resume(throwing: error); done = nil }
    }
}

enum StylePosterError: Error, CustomStringConvertible {
    case noSVG(String)
    var description: String { if case .noSVG(let tail) = self { "no SVG in the reply (ends: \(tail))" } else { "" } }
}
