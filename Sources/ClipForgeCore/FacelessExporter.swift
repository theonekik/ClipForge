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
    nonisolated public static func exportURL(_ project: Project, aspect: AspectPreset, package: ProjectPackage) -> URL {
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

        // Sound needs only the timings and the page's cues, so it mixes on
        // other cores while the pages draw.
        let startMix = { (events: [AudioMixer.Cue]) -> Task<URL, Error> in
            var cues = events
            if plan.sound.effects, let design = plan.sound.design {
                let chapters = plan.shotsByChapter.dropFirst().compactMap { $0.lowerBound < timings.count ? timings[$0.lowerBound].start : nil }
                // The page's own cues stay; the designer adds cuts and chapters.
                cues += SoundDesigner.cues(design, cuts: timings.dropFirst().map(\.start), chapters: chapters,
                                           duration: plan.duration, lookCut: look.cutSound)
            } else if plan.sound.effects {
                if let cut = look.cutSound {
                    for t in timings.dropFirst() { cues.append(.init(time: t.start, sound: cut, gain: -16)) }
                }
                if let chapter = look.chapterSound {
                    for range in plan.shotsByChapter.dropFirst() where range.lowerBound < timings.count {
                        cues.append(.init(time: timings[range.lowerBound].start, sound: chapter, gain: -12))
                    }
                }
            } else { cues = [] }
            return Task { try await self.mixSound(plan: plan, track: track, cues: cues) }
        }
        var mixTask: Task<URL, Error>?

        // 1 + 2. Pictures and captions, drawn together by a pool of pages.
        var pieces: [URL] = []
        var captionPieces: [URL] = []
        var pageEvents: [AudioMixer.Cue] = []
        let captionStyle = look.captions?.style ?? project.captions.style
        let wantCaptions = project.captions.style != .off && captionStyle != .off
        switch look.kind {
        case .templates:
            mixTask = startMix([])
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
            if wantCaptions {
                let jobs = captionJobs(track: track, style: project.captions.style, aspect: aspect, format: format,
                                       frames: totalFrames)
                captionPieces = jobs.map(\.url)
                try await runJobs(jobs.filter { !FileManager.default.fileExists(atPath: $0.url.path) }, format: format,
                                  first: renderer) { f in progress(.init(fraction: 0.6 + f * 0.2, message: "Drawing captions")) }
            }
        case .film:
            let caps = wantCaptions ? Self.captionParams(track: track, style: project.captions.style, aspect: aspect,
                                                         duration: Double(totalFrames) / fps) : nil
            let film = try await filmJobs(plan: plan, project: project, look: look, aspect: aspect, format: format,
                                          bounds: bounds, captions: caps, renderer: renderer) { f, label in
                progress(.init(fraction: f * 0.8, message: label))
            }
            pieces = film.jobs.map(\.url)
            pageEvents = film.events
            mixTask = startMix(pageEvents)
            let jobs = film.jobs
            let missing = jobs.filter { !FileManager.default.fileExists(atPath: $0.url.path) }
            let t0 = Date()
            try await runJobs(missing, format: format, first: renderer) { f in
                progress(.init(fraction: f * 0.8, message: "Drawing pictures and captions"))
            }
            if !missing.isEmpty {
                FileHandle.standardError.write(Data(String(format: "drew %d pieces (%d frames) in %.1f s with %d pages\n",
                    missing.count, missing.map(\.frames).reduce(0, +), Date().timeIntervalSince(t0),
                    min(Self.workers, missing.count)).utf8))
            }
        }

        // 3. Sound, mixed in the background while the pictures were drawn.
        progress(.init(fraction: 0.8, message: "Mixing sound"))
        let mix = try await (mixTask ?? startMix(pageEvents)).value

        // 4. Composite and encode.
        progress(.init(fraction: 0.85, message: "Encoding MP4"))
        let out = output ?? Self.exportURL(project, aspect: aspect, package: package)
        let t1 = Date()
        try await compose(pieces: pieces, captions: captionPieces, audio: mix, format: format,
                          duration: Double(totalFrames) / fps, to: out)
        FileHandle.standardError.write(Data(String(format: "encoded MP4 in %.1f s\n", Date().timeIntervalSince(t1)).utf8))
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
        try await Self.write(url: url, frames: frames, codec: .hevc, format: format, renderer: renderer,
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

    /// One piece of video to draw: `frames` frames from frame `from` of a page.
    struct Job {
        enum Page { case film(page: URL, root: URL, params: [String: Any]), captions(params: [String: Any]) }
        let url: URL
        let from: Int
        let frames: Int
        let codec: MovieWriter.Codec
        let page: Page
        let pageKey: String
        /// Captions drawn over every frame (film looks), and their page's key.
        var overlay: [String: Any]? = nil
        var overlayKey: String? = nil
    }

    /// How many pages draw at once. Each is its own WebKit process, so they
    /// run on separate cores; past four the encoder and GPU are the limit.
    static var workers: Int {
        if let s = ProcessInfo.processInfo.environment["CLIPFORGE_RENDER_WORKERS"], let n = Int(s), n > 0 { return n }
        return max(1, min(2, ProcessInfo.processInfo.activeProcessorCount / 2))
    }

    /// The film look's pieces: each chapter, cut at shot boundaries into parts
    /// of about 15 seconds so several pages can draw one chapter at once. A
    /// part's cache key is its chapter's content and its frame range, so an
    /// edit re-draws only its own chapter.
    private func filmJobs(plan: FacelessPlan, project: Project, look: Look, aspect: AspectPreset,
                          format: RenderFormat, bounds: [Int], captions: [String: JSONValue]?, renderer: TemplateRenderer,
                          progress: @MainActor (Double, String) -> Void) async throws
        -> (jobs: [Job], events: [AudioMixer.Cue]) {
        let captionKey = captions.map { "captions-" + ContentHash.key([templates.sourceData("captions"), ContentHash.json($0)]) }
        let captionParams = captions?.mapValues(\.foundation)
        guard let page = look.page else { throw ExportError.unknownLook(look.id) }
        let params = filmParams(plan: plan, project: project, look: look, aspect: aspect, format: format)
        let source = looks.sourceData(look.id) + templates.sourceData("runtime")
        var shared = params; shared["shots"] = nil; shared["chapters"] = nil; shared["duration"] = nil
        let maxPart = 15 * format.fps
        let pageURL = looks.folder(look.id).appendingPathComponent(page)
        let root = looks.servedRoot(look.id)
        let foundation = params.mapValues(\.foundation)
        let pageKey = "film-" + ContentHash.key([source, ContentHash.json(params)])
        var jobs: [Job] = []
        for (ci, range) in plan.shotsByChapter.enumerated() {
            let own = Array(params["shots"]?.array?[range] ?? [])
            let chapterKey = ContentHash.key([source, ContentHash.json(shared), ContentHash.json(own)])
            let end = ci + 1 == plan.shotsByChapter.count ? bounds.last! : bounds[range.upperBound]
            var first = range.lowerBound
            while first < range.upperBound {
                let from = bounds[first]
                let stop = { (e: Int) in e < range.upperBound ? bounds[e] : end }
                // Grow the part shot by shot while it stays under maxPart (always at least one shot).
                var e = first + 1
                while e < range.upperBound, stop(e + 1) - from <= maxPart { e += 1 }
                if end - stop(e) < format.fps * 4 { e = range.upperBound }   // no tiny tail parts
                let to = stop(e)
                first = e
                guard to > from else { continue }
                let key = ContentHash.key([Data(chapterKey.utf8), Data((captionKey ?? "no captions").utf8),
                                           Data("\(format.width)x\(format.height)@\(format.fps)#\(from)-\(to)|v2".utf8)])
                jobs.append(Job(url: package.sceneCache.appendingPathComponent("film-\(look.id)-\(ci)-\(key).mp4"),
                                from: from, frames: to - from, codec: .hevc,
                                page: .film(page: pageURL, root: root, params: foundation), pageKey: pageKey,
                                overlay: captionParams, overlayKey: captionKey))
            }
        }
        jobs = jobs.filter { $0.frames > 0 }
        let eventsURL = package.sceneCache.appendingPathComponent(
            "events-\(ContentHash.key([source, ContentHash.json(params)])).json")
        if let data = try? Data(contentsOf: eventsURL),
           let cached = try? JSONDecoder().decode([AudioMixer.Cue].self, from: data) {
            return (jobs, cached)
        }
        progress(0, "Opening the look")
        _ = try await renderer.load(page: pageURL, servedFrom: root, params: foundation)
        var events: [AudioMixer.Cue] = []
        for e in try await renderer.events() {
            guard let t = (e["t"] as? NSNumber)?.doubleValue else { continue }
            let sound = (e["sfx"] as? String) ?? (e["sound"] as? String) ?? (e["type"] as? String) ?? ""
            guard AudioMixer.effects.contains(sound) else { continue }
            events.append(.init(time: t, sound: sound, gain: (e["gain"] as? NSNumber)?.doubleValue ?? -12))
        }
        try? JSONEncoder().encode(events).write(to: eventsURL)
        return (jobs, events)
    }

    /// Draws `jobs` with a pool of pages working at once (the first is
    /// `first`), each taking the next piece when it finishes one.
    private func runJobs(_ jobs: [Job], format: RenderFormat, first: TemplateRenderer,
                         progress: @escaping @MainActor (Double) -> Void) async throws {
        guard !jobs.isEmpty else { return }
        // Longest first, so the pool finishes together.
        let queue = JobQueue(jobs.sorted { $0.frames > $1.frames })
        let total = Double(max(1, jobs.map(\.frames).reduce(0, +)))
        let count = min(Self.workers, jobs.count)
        let tasks = (0..<count).map { w in
            Task { @MainActor in
                try await self.work(queue: queue, renderer: w == 0 ? first : TemplateRenderer(format: format),
                                    format: format, total: total, progress: progress)
            }
        }
        try await withTaskCancellationHandler {
            do { for t in tasks { try await t.value } }
            catch { tasks.forEach { $0.cancel() }; throw error }
        } onCancel: { tasks.forEach { $0.cancel() } }
    }

    /// One page of the pool: draws pieces from the queue until it's empty.
    private func work(queue: JobQueue, renderer: TemplateRenderer, format: RenderFormat, total: Double,
                      progress: @escaping @MainActor (Double) -> Void) async throws {
        renderer.resize(to: format)
        var loaded: String?
        var overlay: TemplateRenderer?
        var overlayLoaded: String?
        while let item = queue.take() {
            try Task.checkCancellation()
            let n = item.index, job = item.job
            if loaded != job.pageKey {
                switch job.page {
                case .film(let page, let root, let params):
                    _ = try await renderer.load(page: page, servedFrom: root, params: params)
                case .captions(let params):
                    _ = try await renderer.load(template: templates.entry("captions"), root: templates.root,
                                                params: params, transparent: true)
                }
                loaded = job.pageKey
            }
            if let params = job.overlay, let key = job.overlayKey {
                if overlay == nil { overlay = TemplateRenderer(format: format) }
                if overlayLoaded != key {
                    _ = try await overlay!.load(template: templates.entry("captions"), root: templates.root,
                                                params: params, transparent: true)
                    overlayLoaded = key
                }
            }
            do {
                try await Self.write(url: job.url, frames: job.frames, codec: job.codec, format: format,
                                     renderer: renderer, overlay: job.overlay == nil ? nil : overlay, start: job.from) { f in
                    queue.progress[n] = f * Double(job.frames)
                    progress(queue.progress.values.reduce(0, +) / total)
                }
            } catch where (renderer.crashed || overlay?.crashed == true) && !item.retried {
                // WebKit dropped a page mid-piece (memory pressure): reload and redo this piece once.
                try? FileManager.default.removeItem(at: job.url)
                loaded = nil; overlayLoaded = nil
                if overlay?.crashed == true { overlay = nil }
                queue.progress[n] = 0
                queue.retry(item)
            }
        }
    }

    @MainActor final class JobQueue {
        private var jobs: [Job]
        private var next = 0
        private var again: [(index: Int, job: Job, retried: Bool)] = []
        var progress: [Int: Double] = [:]
        init(_ jobs: [Job]) { self.jobs = jobs }
        func take() -> (index: Int, job: Job, retried: Bool)? {
            if !again.isEmpty { return again.removeFirst() }
            guard next < jobs.count else { return nil }
            defer { next += 1 }
            return (next, jobs[next], false)
        }
        func retry(_ item: (index: Int, job: Job, retried: Bool)) { again.append((item.index, item.job, true)) }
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

    /// The caption layer in parts of about a minute, drawn alongside the pictures.
    private func captionJobs(track: VoiceTrack, style: CaptionSettings.Style, aspect: AspectPreset,
                             format: RenderFormat, frames: Int) -> [Job] {
        let params = Self.captionParams(track: track, style: style, aspect: aspect,
                                        duration: Double(frames) / Double(format.fps))
        let key = ContentHash.key([templates.sourceData("captions"), ContentHash.json(params),
                                   Data("\(format.width)x\(format.height)@\(format.fps)#\(frames)".utf8)])
        let part = 60 * format.fps
        let parts = max(1, Int((Double(frames) / Double(part)).rounded()))
        let size = Int((Double(frames) / Double(parts)).rounded(.up))
        let foundation = params.mapValues(\.foundation)
        return stride(from: 0, to: frames, by: size).map { from in
            let n = min(size, frames - from)
            return Job(url: package.sceneCache.appendingPathComponent("captions-\(key)-\(from).mov"), from: from, frames: n,
                       codec: .hevcWithAlpha, page: .captions(params: foundation), pageKey: "captions-" + key)
        }
    }

    /// Writes `frames` frames starting at frame `start` of the loaded page.
    /// Frames whose `__frameKey` matches the previous one reuse its image.
    private static func write(url: URL, frames: Int, codec: MovieWriter.Codec, format: RenderFormat,
                              renderer: TemplateRenderer, overlay: TemplateRenderer? = nil, start: Int,
                              progress: @MainActor (Double) -> Void) async throws {
        let partial = url.deletingPathExtension().appendingPathExtension("partial." + url.pathExtension)
        let writer = try MovieWriter(url: partial, format: format, codec: codec)
        var lastKey: String?, lastImage: CGImage?
        var lastOverlayKey: String?, lastOverlay: CGImage?
        for i in 0..<frames {
            try Task.checkCancellation()
            let t = Double(start + i) / Double(format.fps)
            // One round trip per page: a page seeks only when its frame's key changed.
            let (key, same) = try await renderer.step(to: t, lastKey: lastKey)
            if !same || lastImage == nil {
                lastImage = try await renderer.snapshot(); lastKey = key
            }
            if let overlay {
                let (okey, osame) = try await overlay.step(to: t, lastKey: lastOverlayKey)
                if !osame || lastOverlay == nil {
                    lastOverlay = try await overlay.snapshot(); lastOverlayKey = okey
                }
                try await writer.append([lastImage!, lastOverlay!])
            } else {
                try await writer.append(lastImage!)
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

    private func compose(pieces: [URL], captions: [URL], audio: URL, format: RenderFormat, duration: Double,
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
        if !captions.isEmpty,
           let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: OverlayCompositor.overlayTrackID) {
            var at = CMTime.zero
            for url in captions where at < total {
                let asset = AVURLAsset(url: url)
                guard let source = try await asset.loadTracks(withMediaType: .video).first else { continue }
                let d = try await asset.load(.duration)
                try track.insertTimeRange(CMTimeRange(start: .zero, duration: min(d, total - at)), of: source, at: at)
                at = at + d
            }
            let vc = AVMutableVideoComposition()
            vc.customVideoCompositorClass = OverlayCompositor.self
            vc.renderSize = CGSize(width: format.width, height: format.height)
            vc.frameDuration = CMTime(value: 1, timescale: CMTimeScale(format.fps))
            vc.instructions = [OverlayInstruction(timeRange: CMTimeRange(start: .zero, duration: total),
                                                  baseTransform: .identity, framing: .fill)]
            videoComposition = vc
        }
        // Audio last: an automatic track ID would otherwise take the overlay's.
        let audioAsset = AVURLAsset(url: audio)
        if let source = try await audioAsset.loadTracks(withMediaType: .audio).first,
           let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let d = try await audioAsset.load(.duration)
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: min(d, total)), of: source, at: .zero)
        }
        try? FileManager.default.removeItem(at: out)
        // Pictures already final (captions drawn in): copy them, no second encode.
        let preset = videoComposition == nil ? AVAssetExportPresetPassthrough : AVAssetExportPresetHighestQuality
        guard let session = AVAssetExportSession(asset: composition, presetName: preset) else {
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
