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
    func run(_ title: String, _ work: @escaping @MainActor (Job) async throws -> Void) -> Job {
        let job = Job(title: title)
        jobs.insert(job, at: 0)
        if jobs.count > 30 { jobs.removeLast(jobs.count - 30) }
        job.task = Task { @MainActor in
            do {
                try await work(job)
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
    var minutes = 9.0
    var look = LookCatalog.defaultLookID
    var formats: [AspectPreset] = [.landscape16x9, .portrait9x16]
    var captions = CaptionSettings.Style.pop
    var music = "look"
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
    func createFaceless(_ r: FacelessRequest) async {
        guard let looks, let look = looks.look(r.look) ?? looks.defaultLook else { errorMessage = "No looks are installed."; return }
        busyStatus = "Starting"
        defer { busyStatus = nil }
        do {
            var title = r.title.trimmingCharacters(in: .whitespaces)
            var script = r.script
            if r.source == .idea {
                let written = try await ScriptWriter(settings: settings).write(
                    .init(idea: r.idea, minutes: r.minutes, audience: channel.audience, lookName: look.name)) { s in
                        await MainActor.run { self.busyStatus = s }
                    }
                script = written.script
                if title.isEmpty { title = written.title }
            }
            if title.isEmpty { title = String(script.split(separator: "\n").first { !$0.hasPrefix("#") }?.prefix(50) ?? "Faceless video") }
            var project = Project(title: title, kind: .faceless)
            project.formats = r.formats.isEmpty ? look.defaultFormats : r.formats
            project.aspect = project.formats.first ?? .landscape16x9
            project.voice = channel.voice ?? self.project.voice
            if let c = look.captions { project.captions = c }
            project.captions.style = r.captions
            var plan = FacelessPlan(look: look.id, chapters: [])
            plan.sound.music = r.music == "none" ? nil : r.music == "look" ? look.music.map { "bed:" + $0 } : "bed:" + r.music
            project.faceless = plan
            let pkg = ProjectPackage(url: Self.newProjectURL(title: title))
            _ = try ProjectPackage.create(at: pkg.url, project: project)
            let settings = self.settings, templates = self.catalog
            _ = try await FacelessBuilder(settings: settings, templates: templates)
                .build(&project, script: script, look: look, package: pkg) { s in await MainActor.run { self.busyStatus = s } }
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
        activity.run("Rebuild \(project.title)") { [weak self] job in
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
        activity.run(only?.count == 1 ? "Redesign one shot" : "Redesign shots") { [weak self] job in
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

    func exportFaceless(_ only: AspectPreset? = nil) {
        guard let package, let catalog, let looks else { return }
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
        enum Level { case ok, warn, fail }
        let id = UUID()
        let level: Level
        let text: String
        var shot: Shot.ID?
    }

    /// Plain checks a person would make before publishing.
    var facelessChecks: [Check] {
        guard let plan = project.faceless else { return [] }
        var out: [Check] = []
        if let track = plan.voiceTrack {
            out.append(track.heardFraction >= 0.9 ? Check(level: .ok, text: String(format: "Every word is timed (%.0f%% heard)", track.heardFraction * 100))
                       : Check(level: .warn, text: String(format: "Only %.0f%% of words were heard clearly; captions may drift", track.heardFraction * 100)))
            for f in track.fallbacks { out.append(Check(level: .warn, text: "Voice: \(f)")) }
        } else { out.append(Check(level: .fail, text: "No voice yet")) }
        if !plan.voiceIsCurrent && plan.voiceTrack != nil { out.append(Check(level: .fail, text: "The script changed: rebuild the voice")) }
        let timings = plan.timings()
        // Hook: something on screen in the first two seconds.
        if let first = plan.shots.first {
            let hasPop = (first.params["overlays"]?.array?.isEmpty == false) || first.template != nil
            out.append(hasPop ? Check(level: .ok, text: "The first shot has a hook on screen", shot: first.id)
                       : Check(level: .warn, text: "The first shot has nothing on screen to hook the viewer", shot: first.id))
        }
        let plain = plan.shots.indices.filter { plan.shots[$0].template == nil && (plan.shots[$0].params["overlays"]?.array ?? []).isEmpty }
        if plan.shots.count > 0 {
            let share = Double(plain.count) / Double(plan.shots.count)
            out.append(share < 0.3 ? Check(level: .ok, text: "\(plan.shots.count - plain.count) of \(plan.shots.count) shots have a pop-in")
                       : Check(level: .warn, text: "\(plain.count) of \(plan.shots.count) shots have no pop-in", shot: plain.first.map { plan.shots[$0].id }))
        }
        for (i, t) in timings.enumerated() where t.end - t.start > 9 {
            out.append(Check(level: .warn, text: String(format: "Shot %d holds %.0f s", i + 1, t.end - t.start), shot: plan.shots[i].id))
        }
        let minutes = plan.duration / 60
        out.append(Check(level: .ok, text: String(format: "Length %d:%02d · %d chapters", Int(minutes), Int(plan.duration) % 60, plan.chapters.count)))
        return out
    }
}

extension JSONValue {
    var array: [JSONValue]? { if case .array(let a) = self { return a } else { return nil } }
}
