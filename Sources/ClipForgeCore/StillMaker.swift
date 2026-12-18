import AVFoundation
import AppKit
import CoreText
import Foundation

/// Stills made from a finished video: YouTube thumbnails (1280×720) and an
/// Instagram carousel (1080×1350 slides). The planning model picks the words
/// and the moments; the pictures are real frames of the video.
public struct StillMaker {
    public let package: ProjectPackage
    public let settings: AppSettings
    /// With these, pictures are drawn fresh by the look (no burned-in captions);
    /// without them, they're taken from the exported film.
    public var looks: LookCatalog?
    public var templates: TemplateCatalog?
    public init(package: ProjectPackage, settings: AppSettings, looks: LookCatalog? = nil, templates: TemplateCatalog? = nil) {
        self.package = package; self.settings = settings; self.looks = looks; self.templates = templates
    }

    public enum Failure: Error, CustomStringConvertible {
        case needsExport, noModel, invalid(String)
        public var description: String {
            switch self {
            case .needsExport: "Export the video first: the pictures come from the finished film."
            case .noModel: "Choose a planning model in Settings → Models."
            case .invalid(let s): s
            }
        }
    }

    // MARK: Thumbnails

    /// Three thumbnail options, each a few punchy words over a strong moment.
    public func thumbnails(_ project: Project, count: Int = 3) async throws -> [URL] {
        let (video, shots) = try source(project, prefer: .landscape16x9)
        let reply = try await ask("""
        Video title: \(project.title)
        Moments (index, seconds, words spoken):
        \(shots.prefix(80).map { "\($0.i). \(Int($0.t))s: \($0.text)" }.joined(separator: "\n"))

        Design \(count) different YouTube thumbnails. Each: 2-4 words of big text that create curiosity (not the title repeated), \
        and the index of the moment whose picture fits best. One word may be the accent. Reply with JSON only: \
        {"thumbnails": [{"text": "...", "accent": "<one word of the text>", "moment": n}]}
        """, step: "Thumbnails")
        let list = (reply["thumbnails"] as? [[String: Any]] ?? []).prefix(count)
        guard !list.isEmpty else { throw Failure.invalid("the model didn't suggest thumbnails") }
        let dir = package.exports.appendingPathComponent("thumbnails")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let grab = try await frames(project, aspect: .landscape16x9, video: video)
        var out: [URL] = []
        for (n, t) in list.enumerated() {
            let i = (t["moment"] as? Int) ?? shots[min(n * 7, shots.count - 1)].i
            let at = shots.first { $0.i == i }?.t ?? shots[0].t
            guard let frame = try await grab(at) else { continue }
            let image = Self.compose(size: CGSize(width: 1280, height: 720), frame: frame,
                                     text: (t["text"] as? String ?? project.title).uppercased(),
                                     accent: (t["accent"] as? String)?.uppercased(), layout: .thumbnail)
            let url = dir.appendingPathComponent("thumbnail-\(n + 1).png")
            try Self.png(image, to: url)
            out.append(url)
        }
        return out
    }

    // MARK: Carousel

    /// A swipeable carousel that tells the video's story in 6–8 slides.
    public func carousel(_ project: Project) async throws -> [URL] {
        let (video, shots) = try source(project, prefer: .portrait9x16)
        let script = project.faceless?.chapters.map { "## \($0.title)\n\($0.text)" }.joined(separator: "\n\n") ?? ""
        let reply = try await ask("""
        Turn this video into an Instagram carousel of 6 to 8 slides. Slide 1 is a hook that makes people swipe; the middle \
        slides each carry one idea in at most 18 words; the last slide is a short takeaway. Pick for each slide the moment \
        whose picture fits. Reply with JSON only: {"slides": [{"head": "<max 6 words>", "body": "<max 18 words or empty>", "moment": n}]}

        Title: \(project.title)
        Script:
        \(script.prefix(6000))

        Moments (index, seconds, words):
        \(shots.prefix(80).map { "\($0.i). \(Int($0.t))s: \($0.text)" }.joined(separator: "\n"))
        """, step: "Carousel")
        let slides = reply["slides"] as? [[String: Any]] ?? []
        guard !slides.isEmpty else { throw Failure.invalid("the model didn't plan the slides") }
        let dir = package.exports.appendingPathComponent("carousel")
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let grab = try await frames(project, aspect: .portrait9x16, video: video)
        var out: [URL] = []
        for (n, s) in slides.prefix(10).enumerated() {
            let i = (s["moment"] as? Int) ?? shots[min(n * 5, shots.count - 1)].i
            let at = shots.first { $0.i == i }?.t ?? shots[0].t
            guard let frame = try await grab(at) else { continue }
            let image = Self.compose(size: CGSize(width: 1080, height: 1350), frame: frame,
                                     text: s["head"] as? String ?? "", accent: nil,
                                     body: s["body"] as? String, page: "\(n + 1)/\(min(10, slides.count))", layout: .slide)
            let url = dir.appendingPathComponent(String(format: "slide-%02d.png", n + 1))
            try Self.png(image, to: url)
            out.append(url)
        }
        return out
    }

    // MARK: Shared

    private func source(_ project: Project, prefer: AspectPreset) throws -> (URL, [(i: Int, t: Double, text: String)]) {
        let candidates = [prefer, prefer == .landscape16x9 ? .portrait9x16 : .landscape16x9]
            .map { FacelessExporter.exportURL(project, aspect: $0, package: package) }
        guard let video = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }),
              let plan = project.faceless else { throw Failure.needsExport }
        let shots = plan.timings().enumerated().map { i, t in
            (i: i + 1, t: (t.start + t.end) / 2, text: plan.words(of: i).map(\.text).joined(separator: " "))
        }
        guard !shots.isEmpty else { throw Failure.needsExport }
        return (video, shots)
    }

    private func ask(_ prompt: String, step: String) async throws -> [String: Any] {
        guard let profile = settings.model(for: .planning) ?? settings.model(for: .writing), profile.isReady,
              let endpoint = profile.endpoint else { throw Failure.noModel }
        let reply = try await ModelClient(endpoint, step: step).complete(
            system: "You design social media graphics for a video channel. Short, concrete, curiosity-driven words. No emojis, no hashtags.",
            messages: [ChatMessage(.user, prompt)], maxTokens: 2500)
        guard let json = extractJSONObject(reply),
              let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
            throw Failure.invalid("the model's answer couldn't be read")
        }
        return obj
    }

    /// A way to get the picture at a time: the look's own page when we can (clean,
    /// sharp, no captions), else the exported film.
    private func frames(_ project: Project, aspect: AspectPreset, video: URL) async throws -> (Double) async throws -> CGImage? {
        if let looks, let templates, let plan = project.faceless, let look = looks.look(plan.look), let page = look.page {
            let format = aspect == .landscape16x9 ? RenderFormat(width: 1280, height: 720, fps: 30)
                                                  : RenderFormat(width: 1080, height: 1920, fps: 30)
            let params = await FacelessExporter(package: package, templates: templates, looks: looks)
                .filmParams(plan: plan, project: project, look: look, aspect: aspect, format: format)
            let renderer = await TemplateRenderer(format: format)
            _ = try await renderer.load(page: looks.folder(look.id).appendingPathComponent(page), servedFrom: looks.servedRoot(look.id),
                                        params: (JSONValue.object(params).foundation as? [String: Any]) ?? [:])
            return { t in try await renderer.frame(at: t) }
        }
        return { t in try await Self.frame(video, at: t) }
    }

    static func frame(_ video: URL, at t: Double) async throws -> CGImage? {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: video))
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .zero; gen.requestedTimeToleranceAfter = .zero
        return try? await gen.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
    }

    enum Layout { case thumbnail, slide }

    /// The frame, cover-fit, with a dark fade and big type. Draws with Core Graphics only.
    static func compose(size: CGSize, frame: CGImage, text: String, accent: String?, body: String? = nil,
                        page: String? = nil, layout: Layout) -> CGImage {
        let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // Cover-fit the frame.
        let fw = CGFloat(frame.width), fh = CGFloat(frame.height)
        let scale = max(size.width / fw, size.height / fh)
        let w = fw * scale, h = fh * scale
        ctx.interpolationQuality = .high
        ctx.draw(frame, in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h))
        // Fade where the words go (left for thumbnails, bottom for slides).
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let fade = CGGradient(colorsSpace: space, colors: [CGColor(gray: 0, alpha: 0.82), CGColor(gray: 0, alpha: 0)] as CFArray,
                              locations: [0, 1])!
        if layout == .thumbnail {
            ctx.drawLinearGradient(fade, start: .zero, end: CGPoint(x: size.width * 0.62, y: 0), options: [])
        } else {
            ctx.drawLinearGradient(fade, start: .zero, end: CGPoint(x: 0, y: size.height * 0.62), options: [])
        }
        let ember = CGColor(red: 0.93, green: 0.36, blue: 0.24, alpha: 1)
        let amber = CGColor(red: 0.98, green: 0.62, blue: 0.27, alpha: 1)
        // Headline.
        let margin: CGFloat = layout == .thumbnail ? 64 : 80
        let boxWidth = layout == .thumbnail ? size.width * 0.58 : size.width - margin * 2
        var fontSize: CGFloat = layout == .thumbnail ? 132 : 92
        let words = text.split(separator: " ").map(String.init)
        func attributed(_ size: CGFloat) -> NSAttributedString {
            let out = NSMutableAttributedString()
            for (k, word) in words.enumerated() {
                let isAccent = accent.map { word.trimmingCharacters(in: .punctuationCharacters) == $0.trimmingCharacters(in: .punctuationCharacters) } ?? false
                out.append(NSAttributedString(string: word + (k < words.count - 1 ? " " : ""), attributes: [
                    .font: NSFont.systemFont(ofSize: size, weight: .black),
                    .foregroundColor: isAccent ? NSColor(cgColor: amber)! : NSColor.white,
                    .shadow: { let sh = NSShadow(); sh.shadowColor = NSColor.black.withAlphaComponent(0.55)
                               sh.shadowBlurRadius = size / 9; sh.shadowOffset = NSSize(width: 0, height: -size / 30); return sh }(),
                ]))
            }
            return out
        }
        var headline = attributed(fontSize)
        func height(_ s: NSAttributedString) -> CGFloat {
            let fs = CTFramesetterCreateWithAttributedString(s)
            return CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRange(), nil, CGSize(width: boxWidth, height: .greatestFiniteMagnitude), nil).height
        }
        let maxHeight = layout == .thumbnail ? size.height - margin * 2 : size.height * 0.36
        // Shrink until it fits, and until no word has to break mid-word.
        func widest(_ size: CGFloat) -> CGFloat {
            words.map { NSAttributedString(string: $0, attributes: [.font: NSFont.systemFont(ofSize: size, weight: .black)]).size().width }.max() ?? 0
        }
        while (height(headline) > maxHeight || widest(fontSize) > boxWidth - 4), fontSize > 40 { fontSize -= 6; headline = attributed(fontSize) }
        let hh = height(headline)
        var bodyHeight: CGFloat = 0
        var bodyText: NSAttributedString?
        if let body, !body.isEmpty {
            let b = NSAttributedString(string: body, attributes: [.font: NSFont.systemFont(ofSize: 40, weight: .semibold),
                                                                  .foregroundColor: NSColor.white.withAlphaComponent(0.92)])
            bodyText = b; bodyHeight = height(b) + 28
        }
        let top = layout == .thumbnail ? (size.height + hh) / 2 : margin + bodyHeight + hh + 40
        // Accent bar above the headline.
        ctx.setFillColor(ember)
        ctx.fill(CGRect(x: margin, y: top + 22, width: 96, height: 12))
        func draw(_ s: NSAttributedString, y: CGFloat, h: CGFloat) {
            let fs = CTFramesetterCreateWithAttributedString(s)
            let path = CGPath(rect: CGRect(x: margin, y: y - h, width: boxWidth, height: h + 4), transform: nil)
            CTFrameDraw(CTFramesetterCreateFrame(fs, CFRange(), path, nil), ctx)
        }
        draw(headline, y: top, h: hh)
        if let bodyText { draw(bodyText, y: top - hh - 28, h: bodyHeight - 28) }
        if let page {
            let p = NSAttributedString(string: page, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 30, weight: .bold),
                                                                  .foregroundColor: NSColor.white.withAlphaComponent(0.8)])
            let line = CTLineCreateWithAttributedString(p)
            ctx.textPosition = CGPoint(x: size.width - margin - 70, y: size.height - margin)
            CTLineDraw(line, ctx)
        }
        return ctx.makeImage()!
    }

    static func png(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }
}
