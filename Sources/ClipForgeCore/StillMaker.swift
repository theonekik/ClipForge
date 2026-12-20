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
        let prompt = """
        Video title: \(project.title)
        Moments (index, seconds, words spoken):
        \(shots.prefix(80).map { "\($0.i). \(Int($0.t))s: \($0.text)" }.joined(separator: "\n"))

        Design \(count) different YouTube thumbnails. Each: 2-4 words of big text that create curiosity (not the title repeated), \
        and the index of the moment whose picture fits best. One word may be the accent. Reply with JSON only: \
        {"thumbnails": [{"text": "...", "accent": "<one word of the text>", "moment": n}]}
        """
        let reply = try await optionalPlan(prompt, step: "Thumbnails")
        let proposed = (reply["thumbnails"] as? [[String: Any]] ?? []).filter { !($0["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let list = Array((proposed.isEmpty ? Self.localThumbnails(title: project.title, shots: shots, count: count) : proposed).prefix(max(0, count)))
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
    /// Slide length for live carousels: two bars of the upbeat bed, so the
    /// music carries on in time from one slide to the next.
    static var liveSlideSeconds: Double { 2 * 4 * 60 / 118 }

    public func carousel(_ project: Project, live: Bool = false) async throws -> [URL] {
        let (video, shots) = try source(project, prefer: .portrait9x16)
        let script = project.faceless?.chapters.map { "## \($0.title)\n\($0.text)" }.joined(separator: "\n\n") ?? ""
        let prompt = """
        Turn this video into an Instagram carousel of 6 to 8 slides. Slide 1 is a hook that makes people swipe; the middle \
        slides each carry one idea in at most 18 words; the last slide is a short takeaway. Pick for each slide the moment \
        whose picture fits. Reply with JSON only: {"slides": [{"head": "<max 6 words>", "body": "<max 18 words or empty>", "moment": n}]}

        Title: \(project.title)
        Script:
        \(script.prefix(6000))

        Moments (index, seconds, words):
        \(shots.prefix(80).map { "\($0.i). \(Int($0.t))s: \($0.text)" }.joined(separator: "\n"))
        """
        let reply = try await optionalPlan(prompt, step: "Carousel")
        let proposed = (reply["slides"] as? [[String: Any]] ?? []).filter { !($0["head"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let slides = proposed.isEmpty ? Self.localSlides(title: project.title, shots: shots) : proposed
        let dir = package.exports.appendingPathComponent("carousel")
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let grab = try await frames(project, aspect: .portrait9x16, video: video)
        var out: [URL] = []
        var plan: [(at: Double, head: String, body: String?)] = []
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
            if live {
                plan.append((at: at, head: s["head"] as? String ?? "", body: s["body"] as? String))
            }
        }
        if live { out = try await liveSlides(plan, grab: grab, dir: dir) + out }
        return out
    }

    /// Each slide as a looping 4:5 clip: the picture moves (the look plays from the
    /// slide's moment), the words rise in, a slow push-in, and the music runs on
    /// from slide to slide with a whoosh and a hit as each slide lands.
    private func liveSlides(_ plan: [(at: Double, head: String, body: String?)],
                            grab: (Double) async throws -> CGImage?, dir: URL) async throws -> [URL] {
        let fps = 30, length = Self.liveSlideSeconds
        let frames = Int((length * Double(fps)).rounded())
        let size = CGSize(width: 1080, height: 1350)
        let format = RenderFormat(width: 1080, height: 1350, fps: fps)
        // One music bed for the whole carousel, cut into slides.
        let rate = AudioMixer.sampleRate
        let bedURL = dir.appendingPathComponent("bed.wav")
        try MusicBed.render(.upbeat, duration: length * Double(plan.count) + 1, to: bedURL)
        let slideFrames = Int(length * rate)
        let bed = try AudioMixer.read(bedURL, frames: slideFrames * plan.count)
        try? FileManager.default.removeItem(at: bedURL)
        let whoosh = AudioMixer.effect("whoosh") ?? [], hit = AudioMixer.effect("impact") ?? [], pop = AudioMixer.effect("pop") ?? []
        var out: [URL] = []
        for (n, slide) in plan.enumerated() {
            try Task.checkCancellation()
            let silent = dir.appendingPathComponent(String(format: ".slide-%02d-video.mp4", n + 1))
            let writer = try MovieWriter(url: silent, format: format, codec: .h264)
            let start = max(0, slide.at - length / 2)
            var first: CGImage?
            for f in 0..<frames {
                let t = Double(f) / Double(fps)
                guard let picture = try await grab(start + t) else { continue }
                if first == nil { first = picture }
                // Words rise in over 0.5 s and stay; the last 0.4 s fades back to the first picture so it loops.
                let reveal = CGFloat(min(1, max(0, (t - 0.15) / 0.5)))
                let ease = reveal * reveal * (3 - 2 * reveal)
                let zoom = CGFloat(1 + 0.04 * sin(.pi * t / length))
                var image = Self.compose(size: size, frame: picture, text: slide.head, accent: nil, body: slide.body,
                                         page: "\(n + 1)/\(plan.count)", layout: .slide, reveal: ease, zoom: zoom)
                let tail = length - t
                if tail < 0.4, let first {
                    let start = Self.compose(size: size, frame: first, text: slide.head, accent: nil, body: slide.body,
                                             page: "\(n + 1)/\(plan.count)", layout: .slide, reveal: 0, zoom: 1)
                    image = Self.blend(image, start, amount: CGFloat(1 - tail / 0.4))
                }
                try await writer.append(image)
            }
            try await writer.finish()
            // Sound: this slide's stretch of the bed, a whoosh into it and a hit as the words land.
            var audio: AudioMixer.Stereo = [Array(bed[0][(n * slideFrames)..<((n + 1) * slideFrames)]),
                                            Array(bed[1][(n * slideFrames)..<((n + 1) * slideFrames)])]
            func add(_ s: [Float], at t: Double, gain: Float) {
                let a = Int(t * rate)
                for i in 0..<s.count where a + i < slideFrames && a + i >= 0 {
                    audio[0][a + i] += s[i] * gain; audio[1][a + i] += s[i] * gain
                }
            }
            add(whoosh, at: 0, gain: 0.25)
            add(n == 0 ? hit : pop, at: 0.3, gain: n == 0 ? 0.35 : 0.3)
            let audioURL = dir.appendingPathComponent(String(format: ".slide-%02d.m4a", n + 1))
            try AudioMixer.write(audio, to: audioURL)
            let url = dir.appendingPathComponent(String(format: "slide-%02d.mp4", n + 1))
            try await Self.mux(video: silent, audio: audioURL, to: url)
            try? FileManager.default.removeItem(at: silent); try? FileManager.default.removeItem(at: audioURL)
            out.append(url)
        }
        return out
    }

    static func blend(_ a: CGImage, _ b: CGImage, amount: CGFloat) -> CGImage {
        let ctx = CGContext(data: nil, width: a.width, height: a.height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let rect = CGRect(x: 0, y: 0, width: a.width, height: a.height)
        ctx.draw(a, in: rect)
        ctx.setAlpha(max(0, min(1, amount)))
        ctx.draw(b, in: rect)
        return ctx.makeImage()!
    }

    static func mux(video: URL, audio: URL, to out: URL) async throws {
        let composition = AVMutableComposition()
        let v = AVURLAsset(url: video), a = AVURLAsset(url: audio)
        let duration = try await v.load(.duration)
        if let source = try await v.loadTracks(withMediaType: .video).first,
           let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: source, at: .zero)
        }
        if let source = try await a.loadTracks(withMediaType: .audio).first,
           let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let d = try await a.load(.duration)
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: min(d, duration)), of: source, at: .zero)
        }
        try? FileManager.default.removeItem(at: out)
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw CocoaError(.featureUnsupported)
        }
        try await session.export(to: out, as: .mp4)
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

    /// The finished film and its narration provide a dependable local plan.
    static func localThumbnails(title: String, shots: [(i: Int, t: Double, text: String)], count: Int) -> [[String: Any]] {
        guard !shots.isEmpty else { return [] }
        return (0..<max(0, count)).map { n in
            let shot = shots[min(shots.count - 1, n * shots.count / max(1, count))]
            let words = (n == 0 ? title : shot.text).split(whereSeparator: \.isWhitespace).prefix(5).joined(separator: " ")
            return ["text": words.isEmpty ? title : words, "moment": shot.i]
        }
    }

    static func localSlides(title: String, shots: [(i: Int, t: Double, text: String)]) -> [[String: Any]] {
        guard !shots.isEmpty else { return [] }
        let total = min(8, max(1, shots.count))
        return (0..<total).map { n in
            let shot = shots[min(shots.count - 1, n * shots.count / total)]
            let words = shot.text.split(whereSeparator: \.isWhitespace).map(String.init)
            let head = n == 0 ? title : words.prefix(6).joined(separator: " ")
            let body = n == 0 ? words.prefix(18).joined(separator: " ") : words.dropFirst(6).prefix(18).joined(separator: " ")
            return ["head": head, "body": body, "moment": shot.i]
        }
    }

    private func optionalPlan(_ prompt: String, step: String) async throws -> [String: Any] {
        guard let model = settings.model(for: .planning), model.isReady, model.needsKey else { return [:] }
        do { return try await ask(prompt, step: step) }
        catch is CancellationError { throw CancellationError() }
        catch { return [:] }
    }

    private func ask(_ prompt: String, step: String) async throws -> [String: Any] {
        let chain = ModelChain(settings: settings, task: .planning, also: [.writing])
        guard !chain.profiles.isEmpty else { throw Failure.noModel }
        let json = try await chain.ask(step: step, system: "You design social media graphics for a video channel. Short, concrete, curiosity-driven words. No emojis, no hashtags.",
                                       prompt: prompt, maxTokens: 2500) { reply in
            extractJSONObject(reply).flatMap { j in
                (try? JSONSerialization.jsonObject(with: Data(j.utf8))) != nil ? j : nil
            }
        }
        return (try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]) ?? [:]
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
                        page: String? = nil, layout: Layout, reveal: CGFloat = 1, zoom: CGFloat = 1) -> CGImage {
        let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // Cover-fit the frame.
        let fw = CGFloat(frame.width), fh = CGFloat(frame.height)
        let scale = max(size.width / fw, size.height / fh) * zoom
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
        // Words rise in as `reveal` goes 0 → 1.
        let r = max(0, min(1, reveal))
        ctx.saveGState()
        ctx.setAlpha(r)
        ctx.translateBy(x: 0, y: -(1 - r) * 36)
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
        ctx.restoreGState()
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
