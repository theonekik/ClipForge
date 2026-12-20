import AVFoundation
import AppKit
import ClipForgeCore
import Observation
import SwiftUI

/// The steps of a faceless video, left to right.
enum FacelessStage: String, CaseIterable, Identifiable {
    case script, voice, pictures, review, deliver
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var icon: String {
        switch self {
        case .script: "text.alignleft"
        case .voice: "waveform"
        case .pictures: "photo.on.rectangle"
        case .review: "checkmark.seal"
        case .deliver: "square.and.arrow.up"
        }
    }
}

/// Background work you can keep editing through: each job shows its step and
/// progress, and can be cancelled.
@MainActor @Observable
final class Activity {
    @MainActor @Observable
    final class Job: Identifiable {
        enum State { case running, done, failed, cancelled }
        let id = UUID()
        let title: String
        var detail = "Starting"
        var fraction: Double?
        var state = State.running
        let started = Date()
        var finished: Date?
        /// A file the job made (an export), to reveal when it's done.
        var result: URL?
        @ObservationIgnored var task: Task<Void, Never>?
        init(title: String) { self.title = title }
        func cancel() { task?.cancel() }
    }

    private(set) var jobs: [Job] = []
    var running: [Job] { jobs.filter { $0.state == .running } }

    /// Runs `work` as a job; the closure reports progress through the job.
    @discardableResult
    func run(_ title: String, usage project: URL? = nil, _ work: @escaping @MainActor (Job) async throws -> Void) -> Job {
        let job = Job(title: title)
        jobs.insert(job, at: 0)
        if jobs.count > 30 { jobs.removeLast(jobs.count - 30) }
        job.task = Task { @MainActor in
            do {
                // AI calls made by this job count toward that video's usage.
                if let project {
                    try await UsageLog.$sink.withValue(UsageLog.Sink(project: project)) { try await work(job) }
                } else {
                    try await work(job)
                }
                job.state = .done; job.detail = job.result == nil ? "Done" : "Done · \(job.result!.lastPathComponent)"
            } catch is CancellationError {
                job.state = .cancelled; job.detail = "Cancelled"
            } catch {
                job.state = Task.isCancelled ? .cancelled : .failed
                job.detail = Task.isCancelled ? "Cancelled" : "\(error)"
            }
            job.finished = Date(); job.fraction = nil
        }
        return job
    }

    func clearFinished() { jobs.removeAll { $0.state != .running } }
}

/// What a new faceless video starts from.
struct FacelessRequest {
    enum Source: String, CaseIterable, Identifiable { case idea, script; var id: String { rawValue } }
    var source = Source.idea
    var idea = ""
    var script = ""
    var title = ""
    var minutes = 1.0
    var look = LookCatalog.defaultLookID
    var formats: [AspectPreset] = [.landscape16x9, .portrait9x16]
    var captions = CaptionSettings.Style.pop
    var music = "look"
    var voice: VoiceChoice?
    /// The shoot-out pitch you picked, and the model that wrote it.
    var pitch: ScriptShootout.Pitch?
    var pitchWriter: ModelProfile?
    /// The other pitches' models, best score first: they take over if the chosen one fails.
    var pitchBackups: [ModelProfile] = []
}

extension AppModel {
    var channel: ChannelPreset { settings.channel ?? ChannelPreset() }
    var currentLook: Look? { project.faceless.flatMap { looks?.look($0.look) } }

    // MARK: Create

    func newFacelessRequest() -> FacelessRequest {
        var r = FacelessRequest()
        let c = channel
        r.minutes = c.minutes; r.look = c.look; r.formats = c.formats; r.captions = c.captions; r.music = c.music
        return r
    }

    /// Idea or script → a finished faceless project (voice, shots, designs), then opens it.
    func createFaceless(_ r: FacelessRequest, preparedStyle: Studio.Style? = nil) async {
        let sink = UsageLog.Sink()
        await UsageLog.$sink.withValue(sink) { await createFaceless(r, preparedStyle: preparedStyle, usage: sink) }
    }

    private func createFaceless(_ r: FacelessRequest, preparedStyle: Studio.Style?, usage: UsageLog.Sink) async {
        guard let looks, let look = looks.look(r.look) ?? looks.defaultLook else { errorMessage = "No looks are installed."; return }
        busyStatus = "Starting"
        defer { busyStatus = nil }
        do {
            var title = r.title.trimmingCharacters(in: .whitespaces)
            var script = r.script
            if r.source == .idea {
                let written = try await ScriptWriter.write(
                    .init(idea: r.idea, minutes: r.minutes, audience: channel.audience, lookName: preparedStyle?.name ?? look.name,
                          wordsPerMinute: ScriptWriter.wordsPerMinute(engine: (r.voice ?? channel.voice ?? project.voice).engine,
                                                                      settings: settings)),
                    writers: ScriptWriter.writers(preferred: [r.pitchWriter].compactMap { $0 } + r.pitchBackups, settings: settings),
                    outline: r.pitch.map { ScriptWriter.Outline(title: $0.title, chapters: $0.chapters) },
                    hook: r.pitch?.hook) { s in
                        await MainActor.run { self.busyStatus = s }
                    }
                FileHandle.standardError.write(Data("script written by \(written.writer)\n".utf8))
                script = written.script
                if title.isEmpty { title = written.title }
            }
            if title.isEmpty { title = String(script.split(separator: "\n").first { !$0.hasPrefix("#") }?.prefix(50) ?? "Faceless video") }
            var project = Project(title: title, kind: .faceless)
            project.formats = r.formats.isEmpty ? look.defaultFormats : r.formats
            project.aspect = project.formats.first ?? .landscape16x9
            project.voice = r.voice ?? channel.voice ?? self.project.voice
            if let c = look.captions { project.captions = c }
            project.captions.style = r.captions
            var plan = FacelessPlan(look: look.id, chapters: [])
            plan.sound.music = r.music == "none" ? nil : r.music == "look" ? look.music.map { "bed:" + $0 } : "bed:" + r.music
            project.faceless = plan
            let pkg = ProjectPackage(url: Self.newProjectURL(title: title))
            _ = try ProjectPackage.create(at: pkg.url, project: project)
            usage.attach(pkg.url)
            let settings = self.settings, templates = self.catalog
            _ = try await FacelessBuilder(settings: settings, templates: templates)
                .build(&project, script: script, look: look, package: pkg, design: preparedStyle == nil) { s in await MainActor.run { self.busyStatus = s } }
            adopt(faceless: pkg, project)
            showNewVideo = false
        } catch { errorMessage = "Couldn't make the video: \(error)" }
    }

    func adopt(faceless pkg: ProjectPackage, _ project: Project) { open(pkg.url) }

    // MARK: Rebuild after edits

    /// The script as one text with `## Chapter` headings.
    var facelessScript: String {
        (project.faceless?.chapters ?? []).map { "## \($0.title)\n\n\($0.text)" }.joined(separator: "\n\n")
    }

    /// Re-records the voice if the script or voice changed, re-cuts and re-designs the shots.
    func rebuildFaceless(script: String? = nil, design: Bool = true) {
        guard let package, let looks, let look = currentLook ?? looks.defaultLook else { return }
        saveNow()
        let text = script ?? facelessScript
        activity.run("Rebuild \(project.title)", usage: package.url) { [weak self] job in
            guard let self else { return }
            var p = self.project
            let report = try await FacelessBuilder(settings: self.settings, templates: self.catalog)
                .build(&p, script: text, look: look, package: package, design: design) { s in
                    await MainActor.run { job.detail = s }
                }
            self.project = p
            self.reloadFacelessPlayback()
            job.detail = report.description
        }
    }

    /// Asks the planning model to design these shots again (all when nil).
    func redesign(_ ids: Set<Shot.ID>? = nil) {
        guard let look = currentLook, var plan = project.faceless else { return }
        let only = ids.map { ids in Set(plan.shots.indices.filter { ids.contains(plan.shots[$0].id) }) }
        let title = project.title, settings = self.settings, catalog = self.catalog
        activity.run(only?.count == 1 ? "Redesign one shot" : "Redesign shots", usage: package?.url) { [weak self] job in
            let r = try await ShotDesigner(look: look, templates: catalog, settings: settings)
                .design(&plan, title: title, only: only) { s in await MainActor.run { job.detail = s } }
            guard let self, var current = self.project.faceless else { return }
            // Keep edits made while the model was working on other shots.
            for (i, shot) in plan.shots.enumerated() where only?.contains(i) ?? true {
                if let j = current.shots.firstIndex(where: { $0.id == shot.id }) { current.shots[j] = shot }
            }
            self.project.faceless = current
            job.detail = r.description
        }
    }

    func reloadFacelessPlayback() {
        guard let package, let plan = project.faceless, let track = plan.voiceTrack else { return }
        let url = package.media.appendingPathComponent(track.file)
        if (playback?.player.currentItem?.asset as? AVURLAsset)?.url != url || abs((playback?.duration ?? 0) - plan.duration) > 0.01 {
            playback = Playback(url: url, duration: plan.duration)
        }
    }

    // MARK: Export

    func exportFaceless(_ only: AspectPreset? = nil, anyway: Bool = false) {
        guard let package, let catalog, let looks else { return }
        if !anyway, let pending = project.faceless?.pendingLook, pending.state != .ready {
            confirmExportBeforeLook = true
            return
        }
        saveNow()
        let project = self.project
        let formats = only.map { [$0] } ?? project.exportFormats
        // One job, shapes one after another: they share the cache and the Mac's GPU.
        activity.run("Export \(formats.map(\.shortLabel).joined(separator: " + ")) · \(project.title)") { [weak self] job in
            let exporter = FacelessExporter(package: package, templates: catalog, looks: looks)
            for (n, aspect) in formats.enumerated() {
                let url = try await exporter.export(project, aspect: aspect) { p in
                    job.fraction = (Double(n) + p.fraction) / Double(formats.count)
                    job.detail = "\(aspect.shortLabel): \(p.message)"
                }
                job.result = url
                self?.lastExport = url
            }
        }
    }

    // MARK: Shorts

    var shortMoments: [ShortsMaker.Moment] {
        guard let plan = project.faceless, plan.voiceIsCurrent, plan.duration > 70 else { return [] }
        return ShortsMaker().moments(in: plan, count: 3)
    }

    /// Makes a 9:16 Short from a moment (same voice, new shots), designs and
    /// exports it in the background. The long video stays open.
    func makeShort(_ m: ShortsMaker.Moment, open: Bool = false) {
        guard let package, let catalog, let looks, let look = currentLook else { return }
        saveNow()
        let project = self.project, settings = self.settings
        activity.run("Short: \(ShortsMaker.title(for: m, long: project.title))") { [weak self] job in
            job.detail = "Cutting the voice"
            let url = Self.newProjectURL(title: ShortsMaker.title(for: m, long: project.title))
            var (pkg, short) = try ShortsMaker().makeShort(from: project, package: package, moment: m, look: look, into: url)
            if var p = short.faceless {
                do {
                    _ = try await ShotDesigner(look: look, templates: catalog, settings: settings)
                        .design(&p, title: short.title) { s in await MainActor.run { job.detail = s } }
                    short.faceless = p
                    try pkg.save(short)
                } catch { job.detail = "Shots kept simple: \(error)" }
            }
            job.detail = "Exporting 9:16"
            let out = try await FacelessExporter(package: pkg, templates: catalog, looks: looks)
                .export(short, aspect: .portrait9x16) { p in job.fraction = p.fraction; job.detail = "9:16: \(p.message)" }
            job.result = out
            NSDocumentController.shared.noteNewRecentDocumentURL(pkg.url)
            if open { self?.open(pkg.url) }
        }
    }

    /// YouTube thumbnails or an Instagram carousel, drawn from this video's own pictures.
    func makeStills(carousel: Bool, live: Bool = false) {
        guard let package, let catalog, let looks else { return }
        saveNow()
        let project = self.project, settings = self.settings
        activity.run(carousel ? (live ? "Live carousel: " : "Carousel: ") + project.title : "Thumbnails: \(project.title)",
                     usage: package.url) { [weak self] job in
            job.detail = carousel ? (live ? "Planning the slides, then drawing them moving" : "Planning the slides") : "Choosing words and moments"
            let maker = StillMaker(package: package, settings: settings, looks: looks, templates: catalog)
            let urls = carousel ? try await maker.carousel(project, live: live) : try await maker.thumbnails(project)
            job.result = urls.first
            self?.stillsVersion += 1
        }
    }

    /// Whether the carousel was made as moving slides.
    func liveCarouselMade() -> Bool {
        _ = stillsVersion
        guard let dir = package?.exports.appendingPathComponent("carousel") else { return false }
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent("slide-01.mp4").path)
    }

    /// Stills already made for the current project.
    func stills(carousel: Bool) -> [URL] {
        _ = stillsVersion
        guard let dir = package?.exports.appendingPathComponent(carousel ? "carousel" : "thumbnails") else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "png" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Exports already written for the current project, by shape.
    var facelessExports: [(aspect: AspectPreset, url: URL, date: Date)] {
        guard let package else { return [] }
        return AspectPreset.allCases.compactMap { a in
            let url = FacelessExporter.exportURL(project, aspect: a, package: package)
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let date = attrs[.modificationDate] as? Date else { return nil }
            return (a, url, date)
        }
    }

    // MARK: Shots

    var selectedShotIndex: Int? { project.faceless?.shots.firstIndex { $0.id == selectedShot } }

    func shotParamBinding(_ id: Shot.ID, _ key: String) -> Binding<JSONValue?> {
        Binding(
            get: { self.project.faceless?.shots.first { $0.id == id }?.params[key] },
            set: { v in
                guard let i = self.project.faceless?.shots.firstIndex(where: { $0.id == id }) else { return }
                self.project.faceless?.shots[i].params[key] = v
            }
        )
    }

    func select(shot id: Shot.ID, seek: Bool = true) {
        selectedShot = id
        guard seek, let plan = project.faceless, let i = plan.shots.firstIndex(where: { $0.id == id }) else { return }
        let t = plan.timings()
        if i < t.count { playback?.seek(t[i].start + 0.02) }
    }

    /// Follows the playhead in the outline while playing.
    func syncSelection(to time: Double) {
        guard let plan = project.faceless else { return }
        let t = plan.timings()
        if let i = t.lastIndex(where: { $0.start <= time + 0.001 }), i < plan.shots.count, plan.shots[i].id != selectedShot {
            selectedShot = plan.shots[i].id
        }
    }

    // MARK: Review

    struct Check: Identifiable {
        enum Level: Int { case ok, warn, fail }
        enum Group: String, CaseIterable {
            case voice = "Voice", hook = "Hook", timing = "Pop-in timing", repeats = "Repeated pop-ins",
                 pauses = "Pauses", pacing = "Pacing", format = "Format"
            var icon: String {
                switch self {
                case .voice: "waveform"
                case .hook: "bolt"
                case .timing: "clock"
                case .repeats: "square.on.square"
                case .pauses: "pause"
                case .pacing: "metronome"
                case .format: "rectangle.portrait"
                }
            }
        }
        let id = UUID()
        let level: Level
        let group: Group
        let text: String
        var shot: Shot.ID?
    }

    /// The facts a review shows at a glance.
    struct ReviewStats {
        var length = 0.0, shots = 0, chapters = 0, popinShare = 0.0, heard = 0.0
    }

    var reviewStats: ReviewStats {
        guard let plan = project.faceless else { return .init() }
        let withPop = plan.shots.filter { $0.template != nil || !($0.params["overlays"]?.array ?? []).isEmpty }.count
        return ReviewStats(length: plan.duration, shots: plan.shots.count, chapters: plan.chapters.count,
                           popinShare: plan.shots.isEmpty ? 0 : Double(withPop) / Double(plan.shots.count),
                           heard: plan.voiceTrack?.heardFraction ?? 0)
    }

    /// Problems worth a look before publishing (only problems, grouped).
    var facelessChecks: [Check] {
        guard let plan = project.faceless else { return [] }
        var out: [Check] = []
        guard let track = plan.voiceTrack else { return [Check(level: .fail, group: .voice, text: "No voice yet")] }
        if !plan.voiceIsCurrent { out.append(Check(level: .fail, group: .voice, text: "The script changed since the voice was recorded")) }
        if track.heardFraction < 0.9 {
            out.append(Check(level: .warn, group: .voice, text: String(format: "Only %.0f%% of words were heard clearly; captions may drift", track.heardFraction * 100)))
        }
        for f in track.fallbacks { out.append(Check(level: .warn, group: .voice, text: f)) }
        if let first = plan.shots.first, first.template == nil, (first.params["overlays"]?.array ?? []).isEmpty {
            out.append(Check(level: .warn, group: .hook, text: "Nothing pops up in the first shot", shot: first.id))
        }
        let firstSentence = track.words.prefix { !$0.text.hasSuffix(".") && !$0.text.hasSuffix("?") && !$0.text.hasSuffix("!") }.count + 1
        if firstSentence > 18 {
            out.append(Check(level: .warn, group: .hook, text: "The first sentence runs \(firstSentence) words; under 15 lands harder", shot: plan.shots.first?.id))
        }
        var seen: [String: Int] = [:]
        for (i, shot) in plan.shots.enumerated() {
            let said = plan.words(of: i).map { $0.text.lowercased().trimmingCharacters(in: .punctuationCharacters) }
            for o in shot.params["overlays"]?.array ?? [] {
                guard case .object(let d) = o else { continue }
                if let text = d["text"]?.string?.lowercased(), text.count > 3 {
                    if let first = seen[text] {
                        out.append(Check(level: .warn, group: .repeats, text: "\"\(d["text"]?.string ?? "")\" again (first in shot \(first + 1))", shot: shot.id))
                    } else { seen[text] = i }
                }
                if let w = d["word"]?.string?.lowercased(), !w.isEmpty,
                   !said.contains(where: { $0 == w || $0.hasPrefix(w) || (w.count > 3 && $0.hasPrefix(w.prefix(4))) }) {
                    out.append(Check(level: .warn, group: .timing, text: "\"\(d["text"]?.string ?? w)\" waits for a word said elsewhere", shot: shot.id))
                }
            }
        }
        for k in 1..<max(1, track.words.count) where track.words[k].start - track.words[k - 1].end > 1.6 && track.words[k].paragraph == track.words[k - 1].paragraph {
            let shot = plan.shots.lastIndex { $0.firstWord <= k }.map { plan.shots[$0].id }
            out.append(Check(level: .warn, group: .pauses, text: String(format: "%.1f s silence at %@", track.words[k].start - track.words[k - 1].end, clock(track.words[k].start)), shot: shot))
        }
        for (i, t) in plan.timings().enumerated() where t.end - t.start > 9 && i < plan.shots.count {
            out.append(Check(level: .warn, group: .pacing, text: String(format: "Holds %.0f s on one picture", t.end - t.start), shot: plan.shots[i].id))
        }
        let plain = plan.shots.filter { $0.template == nil && ($0.params["overlays"]?.array ?? []).isEmpty }
        if plan.shots.count > 4, Double(plain.count) / Double(plan.shots.count) > 0.3 {
            out.append(Check(level: .warn, group: .pacing, text: "\(plain.count) shots have nothing popping up", shot: plain.first?.id))
        }
        if project.exportFormats == [.portrait9x16], plan.duration > 60 {
            out.append(Check(level: .warn, group: .format, text: "Over a minute: may not count as a Short"))
        }
        return out
    }
}

extension JSONValue {
    var array: [JSONValue]? { if case .array(let a) = self { return a } else { return nil } }
}

// MARK: - Looks and Studio

extension AppModel {
    /// Switches this video to another look and redraws every shot for it.
    func useLook(_ id: String) {
        guard var plan = project.faceless, plan.look != id, let look = looks?.look(id) else { return }
        plan.look = id
        if let m = look.music, plan.sound.music?.hasPrefix("bed:") ?? true { plan.sound.music = "bed:" + m }
        // Fields belong to the old look; keep only what every look shares.
        for i in plan.shots.indices where plan.shots[i].template == nil {
            plan.shots[i].params = plan.shots[i].params.filter { $0.key == "text" }
        }
        if look.preparedRenderer == "board-v1" {
            // Discard old template fields, including per-format overrides, but keep the user's shot cuts.
            for i in plan.shots.indices {
                plan.shots[i].template = nil
                plan.shots[i].params = [:]
                plan.shots[i].overrides = [:]
            }
        }
        ShotFiller.fill(&plan, look: look)
        project.faceless = plan
        redesign()
    }

    /// Has Claude Code make a new look from a Studio style, in the background.
    /// The video keeps its current look until then, and says so on the player;
    /// when the look is ready it switches, even if another video is open by then.
    func makeStudioLook(_ style: Studio.Style, useIt: Bool) {
        guard let root = looks?.root, let videoURL = package?.url else { return }
        let id = Studio.newLookID(for: style, taken: Set(looks?.looks.map(\.id) ?? []))
        // Sample params from this video if it has a voice, so the check uses real narration.
        var sample: [String: JSONValue] = [:]
        if let plan = project.faceless, plan.voiceTrack != nil, let look = currentLook, let looks, let catalog, let package {
            sample = Studio.neutralSample(FacelessExporter(package: package, templates: catalog, looks: looks)
                .filmParams(plan: plan, project: project, look: look, aspect: .landscape16x9,
                            format: AspectPreset.landscape16x9.format(fps: 30)))
        }
        if useIt {
            updatePendingLook(at: videoURL) { $0 = .init(styleID: style.id, styleName: style.name, lookID: id) }
        }
        let job = activity.run("New look: \(style.name)", usage: videoURL) { [weak self] job in
            do {
                if !style.isPrepared && !Studio.isSetUp {
                    try await Studio.setUp { s in await MainActor.run { job.detail = s } }
                }
                guard !sample.isEmpty else { throw Studio.StudioError.failed("this video has no voice yet. Build the voice first, then try again.") }
                let r = try await Studio.makeLook(style: style, id: id, builtInLooks: root, sample: sample) { s in
                    await MainActor.run { job.detail = s }
                }
                guard let self else { return }
                if !r.problems.isEmpty {
                    throw Studio.StudioError.failed("the look didn't pass its check: " + r.problems.prefix(2).joined(separator: "; "))
                }
                self.looks = LookCatalog(root: root)
                job.result = r.folder.appendingPathComponent("poster.png")
                if useIt {
                    self.updatePendingLook(at: videoURL) { $0?.state = .ready; $0?.message = nil }
                    if self.package?.url == videoURL { self.applyReadyLook() }
                }
            } catch {
                if useIt, !(error is CancellationError) {
                    self?.updatePendingLook(at: videoURL) { $0?.state = .failed; $0?.message = "\(error)" }
                } else if useIt {
                    self?.updatePendingLook(at: videoURL) { $0 = nil }
                }
                throw error
            }
        }
        studioJobs[videoURL] = job
    }

    /// The running Studio job for the open video's pending look.
    var pendingLookJob: Activity.Job? {
        guard let url = package?.url, let job = studioJobs[url], job.state == .running else { return nil }
        return job
    }

    /// Changes a video's pending look, whether or not that video is open.
    func updatePendingLook(at url: URL, _ change: (inout FacelessPlan.PendingLook?) -> Void) {
        if package?.url == url, project.faceless != nil {
            change(&project.faceless!.pendingLook)
            saveNow()
            return
        }
        let pkg = ProjectPackage(url: url)
        guard var other = try? pkg.load(), other.faceless != nil else { return }
        change(&other.faceless!.pendingLook)
        try? pkg.save(other)
    }

    /// On opening a video: switch to a look that finished while it was closed,
    /// and notice a build that stopped because ClipForge quit.
    func applyReadyLook() {
        guard let pending = project.faceless?.pendingLook, let url = package?.url else { return }
        switch pending.state {
        case .ready:
            project.faceless!.pendingLook = nil
            if looks?.look(pending.lookID) != nil { useLook(pending.lookID) }
            saveNow()
        case .building where studioJobs[url]?.state != .running:
            updatePendingLook(at: url) { $0?.state = .failed; $0?.message = "The build stopped when ClipForge quit." }
        default: break
        }
    }

    /// Builds the pending look again after it failed.
    func retryPendingLook() {
        guard let pending = project.faceless?.pendingLook,
              let style = Studio.styles().first(where: { $0.id == pending.styleID }) else { return }
        makeStudioLook(style, useIt: true)
    }

    func dismissPendingLook() {
        guard let url = package?.url else { return }
        studioJobs[url]?.cancel()
        updatePendingLook(at: url) { $0 = nil }
    }
}
