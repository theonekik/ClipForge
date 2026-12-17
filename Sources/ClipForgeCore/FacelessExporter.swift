import AVFoundation
import Foundation

/// Renders a faceless project in one shape (16:9, 9:16, …):
///
/// 1. Pictures. A film look's page draws a chapter at a time; a templates
///    look draws each shot with its template. Every piece is cached by a hash
///    of what it draws, so an edit re-renders only what changed.
/// 2. Captions, one transparent layer (HEVC with alpha) over the whole video.
/// 3. Sound: voice track, effects on cuts and page events, ducked music,
///    mastered to the loudness target.
/// 4. All of it composited and encoded to MP4.
@MainActor
public final class FacelessExporter {
    public enum ExportError: Error, CustomStringConvertible {
        case notFaceless, noVoice, staleVoice, unknownLook(String), noLooks
        public var description: String {
            switch self {
            case .notFaceless: "This project isn't a faceless video."
            case .noVoice: "Record the voice first."
            case .staleVoice: "The script changed since the voice was recorded. Record the voice again."
            case .unknownLook(let id): "The look \"\(id)\" isn't installed."
            case .noLooks: "No looks folder was found next to Templates."
            }
        }
    }

    private let package: ProjectPackage
    private let templates: TemplateCatalog
    private let looks: LookCatalog
    private var renderer: TemplateRenderer?

    public init(package: ProjectPackage, templates: TemplateCatalog, looks: LookCatalog) {
        self.package = package; self.templates = templates; self.looks = looks
    }

    /// Where an export of this project in this shape is written.
    public static func exportURL(_ project: Project, aspect: AspectPreset, package: ProjectPackage) -> URL {
        let safeTitle = project.title.replacingOccurrences(of: "[^A-Za-z0-9 _-]", with: "", options: .regularExpression)
        return package.exports.appendingPathComponent(
            "\(safeTitle.isEmpty ? "export" : safeTitle) \(aspect.shortLabel.replacingOccurrences(of: ":", with: "x")).mp4")
    }

    /// Exports every format the project asks for, one after another.
    public func exportAll(_ project: Project,
                          progress: @escaping @MainActor (ExportPipeline.Progress) -> Void = { _ in }) async throws -> [URL] {
        let formats = project.exportFormats
        var urls: [URL] = []
        for (n, aspect) in formats.enumerated() {
            let url = try await export(project, aspect: aspect) { p in
                progress(.init(fraction: (Double(n) + p.fraction) / Double(formats.count),
                               message: "\(aspect.shortLabel): \(p.message)"))
            }
            urls.append(url)
        }
        return urls
    }

    @discardableResult
    public func export(_ project: Project, aspect: AspectPreset, to output: URL? = nil,
                       progress: @escaping @MainActor (ExportPipeline.Progress) -> Void = { _ in }) async throws -> URL {
        guard let plan = project.faceless else { throw ExportError.notFaceless }
        guard let track = plan.voiceTrack else { throw ExportError.noVoice }
        guard plan.voiceIsCurrent else { throw ExportError.staleVoice }
        guard let look = looks.look(plan.look) else { throw ExportError.unknownLook(plan.look) }
        try package.ensureFolders()

        let format = aspect.format(fps: project.fps)
        let fps = Double(format.fps)
        let timings = plan.timings()
        let totalFrames = Int((plan.duration * fps).rounded())
        // Frame where each shot starts; the last shot runs to the end.
        var bounds = timings.map { Int(($0.start * fps).rounded()) }
        bounds.append(totalFrames)
        for i in 1..<bounds.count { bounds[i] = max(bounds[i], bounds[i - 1]) }

        let renderer = self.renderer ?? TemplateRenderer(format: format)
        self.renderer = renderer
        renderer.resize(to: format)

        // 1. Pictures.
        var pieces: [URL] = []
        var pageEvents: [AudioMixer.Cue] = []
        switch look.kind {
        case .templates:
            for i in plan.shots.indices {
                try Task.checkCancellation()
                let frames = bounds[i + 1] - bounds[i]
                guard frames > 0 else { continue }
                pieces.append(try await renderShot(i, plan: plan, project: project, look: look, aspect: aspect,
                                                   format: format, frames: frames, renderer: renderer) { f in
                    progress(.init(fraction: (Double(i) + f) / Double(plan.shots.count) * 0.6,
                                   message: "Drawing shot \(i + 1) of \(plan.shots.count)"))
                })
            }
        case .film:
            let film = try await renderFilm(plan: plan, project: project, look: look, aspect: aspect, format: format,
                                            bounds: bounds, renderer: renderer) { f, label in
                progress(.init(fraction: f * 0.6, message: label))
            }
            pieces = film.pieces
            pageEvents = film.events
        }

        // 2. Captions.
        var captionsURL: URL?
        let captionStyle = look.captions?.style ?? project.captions.style
        if project.captions.style != .off && captionStyle != .off {
            captionsURL = try await renderCaptions(track: track, style: project.captions.style, aspect: aspect,
                                                   format: format, frames: totalFrames, renderer: renderer) { f in
                progress(.init(fraction: 0.6 + f * 0.2, message: "Drawing captions"))
            }
        }

        // 3. Sound.
        progress(.init(fraction: 0.8, message: "Mixing sound"))
        var cues = pageEvents
        if plan.sound.effects {
            if let cut = look.cutSound {
                for t in timings.dropFirst() { cues.append(.init(time: t.start, sound: cut, gain: -16)) }
            }
            if let chapter = look.chapterSound {
                for range in plan.shotsByChapter.dropFirst() where range.lowerBound < timings.count {
                    cues.append(.init(time: timings[range.lowerBound].start, sound: chapter, gain: -12))
                }
            }
        } else { cues = [] }
        let mix = try await mixSound(plan: plan, track: track, cues: cues)

        // 4. Composite and encode.
        progress(.init(fraction: 0.85, message: "Encoding MP4"))
        let out = output ?? Self.exportURL(project, aspect: aspect, package: package)
        try await compose(pieces: pieces, captions: captionsURL, audio: mix, format: format,
                          duration: Double(totalFrames) / fps, to: out)
        progress(.init(fraction: 1, message: "Exported"))
        return out
    }

    // MARK: Pictures

    /// Parameters a template gets for one shot: defaults, style, safe area,
    /// the shot's own fields, and its length.
    func shotParams(_ i: Int, plan: FacelessPlan, project: Project, look: Look, aspect: AspectPreset,
                    seconds: Double) -> (template: String, params: [String: JSONValue]) {
        let shot = plan.shots[i]
        let template = shot.template ?? look.templates?.first ?? "kinetic-title"
        var p = templates.manifest(template)?.defaults ?? [:]
        p.merge((look.style ?? project.style).params) { _, new in new }
        p["safeTop"] = .number(aspect.safeArea.top)
        p["safeBottom"] = .number(aspect.safeArea.bottom)
        p["motion"] = .string(project.motion.rawValue)
        p.merge(shot.params(for: aspect)) { _, new in new }
        p["duration"] = .number(seconds)
        return (template, p)
    }

    private func renderShot(_ i: Int, plan: FacelessPlan, project: Project, look: Look, aspect: AspectPreset,
                            format: RenderFormat, frames: Int, renderer: TemplateRenderer,
                            progress: @MainActor (Double) -> Void) async throws -> URL {
        let fps = Double(format.fps)
        let (template, params) = shotParams(i, plan: plan, project: project, look: look, aspect: aspect,
                                            seconds: Double(frames) / fps)
        let key = ContentHash.key([templates.sourceData(template), ContentHash.json(params),
                                   Data("\(format.width)x\(format.height)@\(format.fps)#\(frames)".utf8)])
        let url = package.sceneCache.appendingPathComponent("shot-\(template)-\(key).mp4")
        if FileManager.default.fileExists(atPath: url.path) { progress(1); return url }
        _ = try await renderer.load(template: templates.entry(template), root: templates.root,
                                    params: params.mapValues(\.foundation), transparent: false)
        try await write(url: url, frames: frames, codec: .hevc, format: format, renderer: renderer,
                        start: 0, progress: progress)
        return url
    }

    /// What a film page receives: the shots with their times and words, the
    /// chapters, the style and the frame.
    public func filmParams(plan: FacelessPlan, project: Project, look: Look, aspect: AspectPreset,
                    format: RenderFormat) -> [String: JSONValue] {
        let timings = plan.timings()
        let map = plan.chapterOfParagraph
        var shots: [JSONValue] = []
        for (i, shot) in plan.shots.enumerated() {
            let words = plan.words(of: i)
            var o = shot.params(for: aspect)
            o["start"] = .number(timings[i].start)
            o["end"] = .number(timings[i].end)
            o["text"] = .string(words.map(\.text).joined(separator: " "))
            let p = words.first?.paragraph ?? 0
            o["chapter"] = .number(Double(p < map.count ? map[p] : 0))
            o["words"] = .array(words.map { .object(["w": .string($0.text), "s": .number($0.start), "e": .number($0.end)]) })
            shots.append(.object(o))
        }
        var chapters: [JSONValue] = []
        for (ci, range) in plan.shotsByChapter.enumerated() where !range.isEmpty {
            chapters.append(.object([
                "title": .string(ci < plan.chapters.count ? plan.chapters[ci].title : ""),
                "start": .number(timings[range.lowerBound].start),
                "end": .number(timings[range.upperBound - 1].end),
            ]))
        }
        var p: [String: JSONValue] = [
            "shots": .array(shots), "chapters": .array(chapters),
            "duration": .number(plan.duration), "fps": .number(Double(format.fps)),
            "width": .number(Double(format.width)), "height": .number(Double(format.height)),
            "orientation": .string(format.width >= format.height ? "landscape" : "portrait"),
            "safeTop": .number(aspect.safeArea.top), "safeBottom": .number(aspect.safeArea.bottom),
            "motion": .string(project.motion.rawValue),
            "title": .string(project.title),
        ]
        p.merge((look.style ?? project.style).params) { _, new in new }
        return p
    }

    private func renderFilm(plan: FacelessPlan, project: Project, look: Look, aspect: AspectPreset,
                            format: RenderFormat, bounds: [Int], renderer: TemplateRenderer,
                            progress: @MainActor (Double, String) -> Void) async throws
        -> (pieces: [URL], events: [AudioMixer.Cue]) {
        guard let page = look.page else { throw ExportError.unknownLook(look.id) }
        let params = filmParams(plan: plan, project: project, look: look, aspect: aspect, format: format)
        let source = looks.sourceData(look.id) + templates.sourceData("runtime")
        let chapters = plan.shotsByChapter
        // One piece per chapter, keyed by the chapter's own shots and frames,
        // plus everything that isn't per shot.
        var shared = params; shared["shots"] = nil; shared["chapters"] = nil; shared["duration"] = nil
        var pieces: [(url: URL, from: Int, to: Int)] = []
        for (ci, range) in chapters.enumerated() {
            let from = bounds[range.lowerBound], to = ci + 1 == chapters.count ? bounds.last! : bounds[range.upperBound]
            let own = Array(params["shots"]?.array?[range] ?? [])
            let key = ContentHash.key([source, ContentHash.json(shared), ContentHash.json(own),
                                       Data("\(format.width)x\(format.height)@\(format.fps)#\(from)-\(to)".utf8)])
            pieces.append((package.sceneCache.appendingPathComponent("film-\(look.id)-\(ci)-\(key).mp4"), from, to))
        }
        let missing = pieces.filter { !FileManager.default.fileExists(atPath: $0.url.path) }
        var events: [AudioMixer.Cue] = []
        let eventsURL = package.sceneCache.appendingPathComponent(
            "events-\(ContentHash.key([source, ContentHash.json(params)])).json")
        if missing.isEmpty, let data = try? Data(contentsOf: eventsURL),
           let cached = try? JSONDecoder().decode([AudioMixer.Cue].self, from: data) {
            return (pieces.map(\.url), cached)
        }
        let root = looks.root.deletingLastPathComponent()
        progress(0, "Opening the look")
        _ = try await renderer.load(page: looks.folder(look.id).appendingPathComponent(page), servedFrom: root,
                                    params: params.mapValues(\.foundation))
        for e in try await renderer.events() {
            guard let t = (e["t"] as? NSNumber)?.doubleValue else { continue }
            let sound = (e["sfx"] as? String) ?? (e["sound"] as? String) ?? (e["type"] as? String) ?? ""
            guard AudioMixer.effects.contains(sound) else { continue }
            events.append(.init(time: t, sound: sound, gain: (e["gain"] as? NSNumber)?.doubleValue ?? -12))
        }
        try? JSONEncoder().encode(events).write(to: eventsURL)
        let total = Double(max(1, missing.map { $0.to - $0.from }.reduce(0, +)))
        var done = 0.0
        for (ci, piece) in pieces.enumerated() where !FileManager.default.fileExists(atPath: piece.url.path) {
            try Task.checkCancellation()
            let frames = piece.to - piece.from
            guard frames > 0 else { continue }
            try await write(url: piece.url, frames: frames, codec: .hevc, format: format, renderer: renderer,
                            start: piece.from) { f in
                progress((done + f * Double(frames)) / total, "Drawing chapter \(ci + 1) of \(pieces.count)")
            }
            done += Double(frames)
        }
        return (pieces.filter { $0.to > $0.from }.map(\.url), events)
    }

    // MARK: Captions

    /// What the captions page receives (also used by the app's preview).
    public static func captionParams(track: VoiceTrack, style: CaptionSettings.Style, aspect: AspectPreset,
                                     duration: Double) -> [String: JSONValue] {
        let reel = style == .pop
        let cues = FacelessCaptions.cues(track.words, maxWords: reel ? 3 : 7, maxChars: reel ? 18 : 42,
                                         uppercase: reel)
        let place = FacelessCaptions.placement(aspect, style: style)
        return [
            "cues": .array(cues.map { cue in .object([
                "s": .number(cue.s), "e": .number(cue.e),
                "words": .array(cue.words.map { .object(["w": .string($0.w), "s": .number($0.s), "e": .number($0.e),
                                                          "key": .bool($0.key)]) }),
            ]) }),
            "style": .string(reel ? "reel" : "clean"), "size": .number(place.size), "y": .number(place.y),
            "duration": .number(duration),
        ]
    }

    private func renderCaptions(track: VoiceTrack, style: CaptionSettings.Style, aspect: AspectPreset,
                                format: RenderFormat, frames: Int, renderer: TemplateRenderer,
                                progress: @MainActor (Double) -> Void) async throws -> URL {
        let params = Self.captionParams(track: track, style: style, aspect: aspect,
                                        duration: Double(frames) / Double(format.fps))
        let key = ContentHash.key([templates.sourceData("captions"), ContentHash.json(params),
                                   Data("\(format.width)x\(format.height)@\(format.fps)#\(frames)".utf8)])
        let url = package.sceneCache.appendingPathComponent("captions-\(key).mov")
        if FileManager.default.fileExists(atPath: url.path) { progress(1); return url }
        _ = try await renderer.load(template: templates.entry("captions"), root: templates.root,
                                    params: params.mapValues(\.foundation), transparent: true)
        try await write(url: url, frames: frames, codec: .hevcWithAlpha, format: format, renderer: renderer,
                        start: 0, progress: progress)
        return url
    }

    /// Writes `frames` frames starting at frame `start` of the loaded page.
    /// Frames whose `__frameKey` matches the previous one reuse its image.
    private func write(url: URL, frames: Int, codec: MovieWriter.Codec, format: RenderFormat,
                       renderer: TemplateRenderer, start: Int, progress: @MainActor (Double) -> Void) async throws {
        let partial = url.deletingPathExtension().appendingPathExtension("partial." + url.pathExtension)
        let writer = try MovieWriter(url: partial, format: format, codec: codec)
        var lastKey: String?, lastImage: CGImage?
        for i in 0..<frames {
            try Task.checkCancellation()
            let t = Double(start + i) / Double(format.fps)
            let key = try await renderer.frameKey(at: t)
            if let key, key == lastKey, let image = lastImage {
                try await writer.append(image)
            } else {
                let image = try await renderer.frame(at: t)
                try await writer.append(image)
                lastKey = key; lastImage = image
            }
            if i % 30 == 0 { progress(Double(i) / Double(frames)) }
        }
        try await writer.finish()
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: partial, to: url)
        progress(1)
    }

    // MARK: Sound

    private func mixSound(plan: FacelessPlan, track: VoiceTrack, cues: [AudioMixer.Cue]) async throws -> URL {
        let voice = package.media.appendingPathComponent(track.file)
        var music = plan.sound.music.map { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : package.media.appendingPathComponent($0) }
        if let mood = MusicBed.mood(of: plan.sound.music) {
            let bed = package.sceneCache.appendingPathComponent("bed-\(mood.rawValue)-\(Int(plan.duration.rounded(.up)))-v1.wav")
            if !FileManager.default.fileExists(atPath: bed.path) {
                let duration = plan.duration
                try await Task.detached(priority: .userInitiated) {
                    try MusicBed.render(mood, duration: duration, to: bed)
                }.value
            }
            music = bed
        }
        let musicStamp = music.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date }
        let key = ContentHash.key([Data(track.file.utf8), ContentHash.json(cues), ContentHash.json(plan.sound),
                                   Data("\(plan.duration)|\(music?.path ?? "")|\(musicStamp?.timeIntervalSince1970 ?? 0)|v1".utf8)])
        let url = package.sceneCache.appendingPathComponent("mix-\(key).m4a")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let partial = package.sceneCache.appendingPathComponent("mix-\(key).partial.m4a")
        let duration = plan.duration, level = plan.sound.musicLevel, target = plan.sound.loudness
        let report = try await Task.detached(priority: .userInitiated) {
            try AudioMixer.mix(voice: voice, duration: duration, cues: cues, music: music, musicLevel: level,
                               loudness: target, to: partial)
        }.value
        FileHandle.standardError.write(Data("mix: \(report)\n".utf8))
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: partial, to: url)
        return url
    }

    // MARK: Composite

    private func compose(pieces: [URL], captions: URL?, audio: URL, format: RenderFormat, duration: Double,
                         to out: URL) async throws {
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: OverlayCompositor.baseTrackID)
        else { throw CocoaError(.featureUnsupported) }
        var cursor = CMTime.zero
        for url in pieces {
            let asset = AVURLAsset(url: url)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { continue }
            let d = try await asset.load(.duration)
            try video.insertTimeRange(CMTimeRange(start: .zero, duration: d), of: track, at: cursor)
            cursor = cursor + d
        }
        let total = cursor
        var videoComposition: AVMutableVideoComposition?
        if let captions {
            let asset = AVURLAsset(url: captions)
            if let source = try await asset.loadTracks(withMediaType: .video).first,
               let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: OverlayCompositor.overlayTrackID) {
                let d = try await asset.load(.duration)
                try track.insertTimeRange(CMTimeRange(start: .zero, duration: min(d, total)), of: source, at: .zero)
                let vc = AVMutableVideoComposition()
                vc.customVideoCompositorClass = OverlayCompositor.self
                vc.renderSize = CGSize(width: format.width, height: format.height)
                vc.frameDuration = CMTime(value: 1, timescale: CMTimeScale(format.fps))
                vc.instructions = [OverlayInstruction(timeRange: CMTimeRange(start: .zero, duration: total),
                                                      baseTransform: .identity, framing: .fill)]
                videoComposition = vc
            }
        }
        // Audio last: an automatic track ID would otherwise take the overlay's.
        let audioAsset = AVURLAsset(url: audio)
        if let source = try await audioAsset.loadTracks(withMediaType: .audio).first,
           let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let d = try await audioAsset.load(.duration)
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: min(d, total)), of: source, at: .zero)
        }
        try? FileManager.default.removeItem(at: out)
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw CocoaError(.featureUnsupported)
        }
        if let videoComposition { session.videoComposition = videoComposition }
        try await session.export(to: out, as: .mp4)
    }
}

// MARK: - Filling shots without a model

/// Gives each shot of a templates look a template and fields from its own
/// words, so a project renders before any model has planned it: a number
/// becomes a big number, a list ("first… second…") key points, anything
/// else a title built from the shot's words. The planning model replaces
/// these with better choices; shots it has set are left alone.
public enum ShotFiller {
    public static func fill(_ plan: inout FacelessPlan, look: Look) {
        guard look.kind == .templates else {
            for i in plan.shots.indices where plan.shots[i].params["text"] == nil {
                plan.shots[i].params["text"] = .string(plan.words(of: i).map(\.text).joined(separator: " "))
            }
            return
        }
        let allowed = Set(look.templates ?? [])
        let map = plan.chapterOfParagraph
        for i in plan.shots.indices where plan.shots[i].template == nil {
            let words = plan.words(of: i).map(\.text)
            let text = words.joined(separator: " ")
            let p = plan.words(of: i).first?.paragraph ?? 0
            let chapter = p < map.count && map[p] < plan.chapters.count ? plan.chapters[map[p]].title : ""
            if allowed.contains("big-number"), let n = firstNumber(words) {
                plan.shots[i].template = "big-number"
                plan.shots[i].params = ["value": .number(n.value), "prefix": .string(n.prefix), "suffix": .string(n.suffix),
                                        "decimals": .number(n.value.rounded() == n.value ? 0 : 1),
                                        "label": .string(clip(words.dropFirst(n.index + 1).joined(separator: " "), 5)),
                                        "context": .string("")]
            } else {
                plan.shots[i].template = allowed.contains("kinetic-title") ? "kinetic-title" : (look.templates?.first ?? "kinetic-title")
                plan.shots[i].params = ["kicker": .string(chapter), "title": .string(clip(text, 7)), "subtitle": .string("")]
            }
        }
    }

    static func clip(_ text: String, _ maxWords: Int) -> String {
        let w = text.split(separator: " ")
        var s = w.prefix(maxWords).joined(separator: " ")
        if w.count > maxWords { s = s.trimmingCharacters(in: CharacterSet(charactersIn: ",;:.!?")) + "…" }
        return s.trimmingCharacters(in: CharacterSet(charactersIn: ",;:"))
    }

    static func firstNumber(_ words: [String]) -> (value: Double, prefix: String, suffix: String, index: Int)? {
        for (i, raw) in words.enumerated() {
            var w = raw.trimmingCharacters(in: CharacterSet(charactersIn: ",.;:!?\"'()"))
            let prefix = w.hasPrefix("$") ? "$" : ""
            w = w.replacingOccurrences(of: "$", with: "").replacingOccurrences(of: ",", with: "")
            var suffix = ""
            if w.hasSuffix("%") { suffix = "%"; w.removeLast() }
            if w.hasSuffix("x") || w.hasSuffix("×") { suffix = "×"; w.removeLast() }
            guard let v = Double(w), v >= 2 || !suffix.isEmpty || !prefix.isEmpty else { continue }
            // Years read better as words than as a counter.
            if suffix.isEmpty && prefix.isEmpty && v >= 1900 && v <= 2100 && v.rounded() == v { continue }
            if i + 1 < words.count, suffix.isEmpty, words[i + 1].lowercased().hasPrefix("percent") { suffix = "%" }
            return (v, prefix, suffix, i)
        }
        return nil
    }
}
