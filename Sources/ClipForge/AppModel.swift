import AVFoundation
import AppKit
import ClipForgeCore
import Observation
import SwiftUI

/// The open project and everything the window does with it.
@MainActor @Observable
final class AppModel {
    private(set) var package: ProjectPackage?
    /// Bumped when thumbnails or carousel slides are made, so their lists refresh.
    var stillsVersion = 0
    var project: Project { didSet { if project != oldValue { scheduleSave() } } }
    let catalog: TemplateCatalog?
    let skills: SkillCatalog
    let skillThumbnails = SkillThumbnails()
    var selection: VideoScene.ID?
    /// Talking head: the selected graphic, and the footage player.
    var selectedBeat: Beat.ID?
    var playback: Playback?
    var showNewVideo = false
    /// A small message that fades on its own (not an alert).
    var notice: String? {
        didSet { if let n = notice { Task { try? await Task.sleep(for: .seconds(8)); if notice == n { notice = nil } } } }
    }
    /// A style picked on the Styles page to start a new video in.
    var newVideoLook: LookChoice?

    /// Opens New Video straight on the faceless form, with `look` already chosen.
    func startVideo(in look: LookChoice, minutes: Double? = nil) {
        newVideoLook = look
        newVideoMinutes = minutes
        showNewVideo = true
    }
    /// New Video opened on one kind of video (a skill id, e.g. talking-head, diagram).
    var newVideoSkill: String?
    /// Length picked on a Home Quick Start card.
    var newVideoMinutes: Double?
    func startVideo(skill id: String) {
        newVideoSkill = id
        showNewVideo = true
    }
    /// Progress text while a new video is being created or graphics suggested.
    var busyStatus: String?
    /// Settings shared with the command-line tool; saved on every change.
    var settings = AppSettings.load() {
        didSet { if settings != oldValue { try? settings.save() } }
    }
    /// Voices each ready engine offers, by engine id.
    var engineVoices: [String: [String]] = [:]
    let voices = VoiceLibrary()
    /// Latest vision review per scene.
    var reviews: [VideoScene.ID: FrameReviewer.SceneReview] = [:]
    var reviewProgress: String?
    private var reviewTask: Task<Void, Never>?
    var narrating: Set<VideoScene.ID> = []
    var exportProgress: ExportPipeline.Progress?
    var lastExport: URL?
    var errorMessage: String?
    var showSafeArea = false
    /// Bumped to restart the preview from the beginning.
    var previewRevision = 0

    // Faceless videos
    var looks: LookCatalog?
    /// The shape shown in the faceless preview.
    var previewAspect: AspectPreset = .landscape16x9
    var selectedShot: Shot.ID?
    var stage: FacelessStage = .pictures
    /// Background work: building, designing, exporting. Shown in Activity.
    let activity = Activity()
    let thumbs = ShotThumbnails()
    /// Studio look builds, by the video they're for.
    var studioJobs: [URL: Activity.Job] = [:]
    /// Asks before exporting while the video's chosen look is still being built.
    var confirmExportBeforeLook = false
    var showCleanup = false
    var showUsage = false
    /// Which page the side rail shows.
    enum Page: Hashable { case home, projects, video, styles }
    var page = Page.home
    var showLooks = false

    private var saveTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var pipeline: ExportPipeline?
    static let lastProjectKey = "lastProjectPath"

    init() {
        // A shared build carries every style and built look: copy them in on first launch.
        Seeder.run(bundleResources: Bundle.main.resourceURL)
        catalog = TemplateCatalog.locateRoot().flatMap { try? TemplateCatalog(root: $0) }
        looks = LookCatalog.locateRoot().map { LookCatalog(root: $0) }
        skills = SkillCatalog.locateRoot().map(SkillCatalog.init) ?? SkillCatalog(root: URL(fileURLWithPath: "/nonexistent"))
        project = .sample()
        if catalog == nil { errorMessage = "ClipForge could not find its templates." }
        cleanUpQuietly()
        // For screenshots and checks: CLIPFORGE_OPEN=<video> opens it, CLIPFORGE_PAGE=styles shows Styles.
        let env = ProcessInfo.processInfo.environment
        if let path = env["CLIPFORGE_OPEN"] { open(URL(fileURLWithPath: path)) }
        if env["CLIPFORGE_PAGE"] == "styles" { page = .styles }
        if let id = env["CLIPFORGE_NEW_IN"] { startVideo(in: Studio.styles().first { $0.id == id }.map { .studio($0) } ?? .ready(id)) }
        if let st = env["CLIPFORGE_STAGE"], let v = FacelessStage(rawValue: st) { stage = v }

        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "--project"), i + 1 < args.count {
            open(URL(fileURLWithPath: args[i + 1]))
        }
        // Otherwise: the start screen (package is nil), with the last video one click away.
        Task { await refreshVoices() }
    }

    // MARK: Projects

    func create(at url: URL) {
        do {
            var url = url
            if url.pathExtension != "clipforge" { url.appendPathExtension("clipforge") }
            let project = Project.sample(title: url.deletingPathExtension().lastPathComponent)
            let pkg = try ProjectPackage.create(at: url, project: project)
            adopt(pkg, project)
        } catch { errorMessage = "Couldn't create the project: \(error.localizedDescription)" }
    }

    func open(_ url: URL) {
        do {
            let pkg = ProjectPackage(url: url)
            adopt(pkg, try pkg.load())
        } catch { errorMessage = "Couldn't open \(url.lastPathComponent): \(error.localizedDescription)" }
    }

    /// Moves a video's package to the Trash (it can be put back from Finder).
    func trash(_ url: URL) {
        if package?.url.standardizedFileURL == url.standardizedFileURL { closeProject() }
        studioJobs[url]?.cancel()
        do { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
        catch { errorMessage = "Couldn't move it to the Trash: \(error.localizedDescription)" }
        if UserDefaults.standard.string(forKey: Self.lastProjectKey) == url.path {
            UserDefaults.standard.removeObject(forKey: Self.lastProjectKey)
        }
    }

    /// Saves and goes back to the start screen.
    func closeProject() {
        saveNow()
        page = .home
        package = nil
        pipeline = nil
        playback = nil
        project = .sample()
        lastExport = nil
    }

    private func adopt(_ pkg: ProjectPackage, _ project: Project) {
        saveNow()
        package = pkg
        page = .video
        pipeline = nil
        self.project = project
        selection = project.scenes.first?.id
        selectedBeat = nil
        selectedShot = project.faceless?.shots.first?.id
        previewAspect = project.exportFormats.first ?? project.aspect
        stage = project.faceless?.shots.isEmpty == false ? .pictures : .script
        reviews = [:]
        lastExport = nil
        if let plan = project.faceless, let track = plan.voiceTrack {
            playback = Playback(url: pkg.media.appendingPathComponent(track.file), duration: plan.duration)
        } else if let footage = project.footage {
            playback = Playback(url: pkg.media.appendingPathComponent(footage.file), duration: footage.duration)
            if footage.face == nil {
                // Projects from before face detection: find the face once, in the background.
                let url = pkg.media.appendingPathComponent(footage.file)
                Task { [weak self] in
                    guard let face = await FaceLocator.locate(url), let self, self.package?.url == pkg.url else { return }
                    self.project.footage?.face = face
                }
            }
        } else {
            playback = nil
        }
        UserDefaults.standard.set(pkg.url.path, forKey: Self.lastProjectKey)
        NSDocumentController.shared.noteNewRecentDocumentURL(pkg.url)
        applyReadyLook()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func saveNow() {
        guard let package else { return }
        do { try package.save(project) }
        catch { errorMessage = "Couldn't save: \(error.localizedDescription)" }
    }

    /// A free name in ~/Movies/ClipForge for a new project.
    static func newProjectURL(title: String) -> URL {
        let dir = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("ClipForge")
        let base = title.replacingOccurrences(of: "[/:\\\\]", with: "-", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces).prefix(60)
        var url = dir.appendingPathComponent("\(base.isEmpty ? "Untitled" : String(base)).clipforge")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(base) \(n).clipforge"); n += 1
        }
        return url
    }

    var currentSkill: Skill? { project.skill.flatMap(skills.skill) }

    // MARK: New videos

    /// Idea → explainer with the chosen skill, then opens it.
    func createExplainer(_ request: ExplainerGenerator.Request) async {
        guard let catalog else { return }
        busyStatus = "Starting"
        defer { busyStatus = nil }
        do {
            let project = try await ExplainerGenerator(catalog: catalog, settings: settings).generate(request) { text in
                await MainActor.run { self.busyStatus = text }
            }
            let pkg = try ProjectPackage.create(at: Self.newProjectURL(title: project.title), project: project)
            adopt(pkg, project)
            showNewVideo = false
        } catch { errorMessage = "\(error)" }
    }

    /// An empty project for a skill (one scene per template it uses).
    func createBlank(skill: Skill, aspect: AspectPreset) {
        var project = Project(title: skill.name, kind: .explainer, skill: skill.id, aspect: aspect,
                              style: skill.style ?? .init(), voice: self.project.voice)
        project.scenes = skill.templates.prefix(3).map { VideoScene(template: $0, params: catalog?.manifest($0)?.defaults ?? [:]) }
        do {
            let pkg = try ProjectPackage.create(at: Self.newProjectURL(title: skill.name), project: project)
            adopt(pkg, project)
            showNewVideo = false
        } catch { errorMessage = "\(error)" }
    }

    /// Video file → talking-head project: import, transcribe on this Mac,
    /// suggest graphics, then open it.
    func createTalkingHead(video: URL, aspect: AspectPreset, speaker: String, suggest: Bool) async {
        let title = video.deletingPathExtension().lastPathComponent
        let pkg = ProjectPackage(url: Self.newProjectURL(title: title))
        busyStatus = "Importing \(video.lastPathComponent)"
        defer { busyStatus = nil }
        var suggestNote: String?
        do {
            try pkg.ensureFolders()
            var footage = try await TalkingHead.importFootage(video, into: pkg)
            busyStatus = String(format: "Transcribing %.0f s of speech on this Mac", footage.duration)
            footage.words = try await Transcriber.transcribe(pkg.media.appendingPathComponent(footage.file))
            var project = Project(title: title, kind: .talkingHead, skill: "talking-head", aspect: aspect, footage: footage)
            if suggest {
                busyStatus = "Planning graphics with \(settings.model(for: .planning)?.name ?? "built-in rules")"
                let result = try await TalkingHead.suggestBeats(for: project, skill: skills.skill("talking-head"),
                                                                model: settings.model(for: .planning),
                                                                speaker: speaker.isEmpty ? nil : speaker)
                project.beats = result.beats
                if !result.usedModel, let note = result.note { suggestNote = note }
            }
            try pkg.save(project)
            adopt(pkg, project)
            showNewVideo = false
            if let note = suggestNote { notice = note }
        } catch {
            try? FileManager.default.removeItem(at: pkg.url)
            // Close the sheet so the message is seen (an alert behind a sheet never shows).
            showNewVideo = false
            errorMessage = "Couldn't import the video: \(error)"
        }
    }

    // MARK: Talking-head graphics

    var selectedBeatIndex: Int? { project.beats.firstIndex { $0.id == selectedBeat } }

    func suggestGraphics() async {
        busyStatus = "Planning graphics with \(settings.model(for: .planning)?.name ?? "built-in rules")"
        defer { busyStatus = nil }
        let speaker = project.beats.first { $0.kind == .lowerThird }?.params["name"]?.string
        do {
            let result = try await TalkingHead.suggestBeats(for: project, skill: skills.skill("talking-head"),
                                                            model: settings.model(for: .planning), speaker: speaker)
            project.beats = result.beats
            if let note = result.note, result.beats.isEmpty { errorMessage = note }
        } catch { errorMessage = "Couldn't suggest graphics: \(error)" }
    }

    func addBeat(_ kind: Beat.Kind) {
        let t = playback?.currentTime ?? 0
        let params: [String: JSONValue] = switch kind {
        case .lowerThird: ["name": .string("Your name"), "role": .string("")]
        case .callout: ["text": .string("Key point")]
        case .stat: ["value": .number(42), "prefix": .string(""), "suffix": .string("%"), "label": .string("what it measures")]
        case .checklist: Beat.checklistParams(title: "", items: [("First step", t + 0.3), ("Second step", t + 2), ("Third step", t + 3.7)])
        case .keyword: ["text": .string("Key idea"), "emoji": .string("")]
        case .zoom: ["scale": .number(1.15)]
        case .cover: ["layout": .string("statement"), "highlight": .array([])]
        }
        let wanted = kind == .checklist ? 6.5 : kind == .cover ? 5 : kind == .zoom ? 2 : 3.5
        let duration = min(wanted, max(0.5, (project.footage?.duration ?? 4) - t))
        let beat = Beat(kind: kind, start: t, duration: duration, params: params)
        project.beats.append(beat)
        project.beats.sort { $0.start < $1.start }
        selectedBeat = beat.id
    }

    func deleteSelectedBeat() {
        guard let i = selectedBeatIndex else { return }
        project.beats.remove(at: i)
        selectedBeat = nil
    }

    func beatBinding<T>(_ id: Beat.ID, _ keyPath: WritableKeyPath<Beat, T>, default fallback: T) -> Binding<T> {
        Binding(
            get: { self.project.beats.first { $0.id == id }?[keyPath: keyPath] ?? fallback },
            set: { value in
                if let i = self.project.beats.firstIndex(where: { $0.id == id }) { self.project.beats[i][keyPath: keyPath] = value }
            }
        )
    }

    // MARK: Scenes

    var selectedIndex: Int? { project.scenes.firstIndex { $0.id == selection } }

    func addScene(template: String) {
        let scene = VideoScene(template: template, params: catalog?.manifest(template)?.defaults ?? [:])
        if let i = selectedIndex { project.scenes.insert(scene, at: i + 1) } else { project.scenes.append(scene) }
        selection = scene.id
    }

    func deleteSelected() {
        guard let i = selectedIndex else { return }
        project.scenes.remove(at: i)
        selection = project.scenes.isEmpty ? nil : project.scenes[min(i, project.scenes.count - 1)].id
    }

    func move(from source: IndexSet, to destination: Int) {
        project.scenes.move(fromOffsets: source, toOffset: destination)
    }

    /// A binding to one property of a scene, found by id (never by list
    /// position, which shifts when scenes are added, removed or moved).
    func binding<T>(_ id: VideoScene.ID, _ keyPath: WritableKeyPath<VideoScene, T>, default fallback: T) -> Binding<T> {
        Binding(
            get: { self.project.scenes.first { $0.id == id }?[keyPath: keyPath] ?? fallback },
            set: { value in
                if let i = self.project.scenes.firstIndex(where: { $0.id == id }) {
                    self.project.scenes[i][keyPath: keyPath] = value
                }
            }
        )
    }

    func headline(of scene: VideoScene) -> String {
        let key = catalog?.manifest(scene.template)?.headline ?? "title"
        return scene.params[key]?.string ?? scene.params[key]?.number.map { String(format: "%g", $0) } ?? ""
    }

    // MARK: Narration

    func refreshVoices() async {
        let engines = settings.speechEngines.filter(\.isReady)
        let lists = await withTaskGroup(of: (String, [String]).self) { group in
            for engine in engines {
                group.addTask { (engine.id, await SpeechSynthesizer(engine: engine).voices()) }
            }
            var out: [String: [String]] = [:]
            for await (id, voices) in group { out[id] = voices }
            return out
        }
        engineVoices = lists
    }

    func narrate(_ id: VideoScene.ID) async {
        guard let package, let i = project.scenes.firstIndex(where: { $0.id == id }) else { return }
        let text = project.scenes[i].script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { project.scenes[i].narration = nil; return }
        narrating.insert(id)
        defer { narrating.remove(id) }
        do {
            let narration = try await Narrator(settings: settings).narrate(project.scenes[i].script,
                                                                           voice: project.voice, into: package)
            if let j = project.scenes.firstIndex(where: { $0.id == id }) { project.scenes[j].narration = narration }
            package.pruneMedia(keeping: project)
        } catch { errorMessage = "\(error)" }
    }

    func narrateAll() async {
        for scene in project.scenes where !scene.narrationIsCurrent(voice: project.voice) {
            await narrate(scene.id)
        }
    }

    var staleNarrationCount: Int {
        project.scenes.filter { !$0.narrationIsCurrent(voice: project.voice) }.count
    }

    // MARK: Vision review

    var isReviewing: Bool { reviewTask != nil }

    func reviewFrames() {
        guard let catalog, reviewTask == nil else { return }
        guard let profile = settings.model(for: .vision), profile.isReady else {
            errorMessage = "Choose a ready vision model for Vision review in Settings → Models."
            return
        }
        let project = self.project
        reviewProgress = "Starting"
        reviewTask = Task {
            defer { reviewTask = nil; reviewProgress = nil }
            do {
                let results = try await FrameReviewer(catalog: catalog, profile: profile).review(project) { [weak self] n, total in
                    self?.reviewProgress = "Reviewing \(min(n + 1, total)) of \(total)"
                }
                for r in results { reviews[r.sceneID] = r }
            } catch is CancellationError {
            } catch { errorMessage = "Review with \(profile.name) failed: \(error)" }
        }
    }

    func cancelReview() { reviewTask?.cancel() }

    // MARK: Export

    var isExporting: Bool { exportTask != nil }

    func export() {
        guard let package, let catalog, exportTask == nil else { return }
        saveNow()
        if project.kind == .faceless { exportFaceless(); return }
        if project.kind == .talkingHead {
            let project = self.project
            exportProgress = .init(fraction: 0, message: "Starting")
            exportTask = Task {
                defer { exportTask = nil; exportProgress = nil }
                do {
                    lastExport = try await TalkingHeadExporter(package: package, catalog: catalog)
                        .export(project) { p in self.exportProgress = p }
                } catch is CancellationError {
                } catch { errorMessage = "Export failed: \(error)" }
            }
            return
        }
        let pipeline = self.pipeline ?? ExportPipeline(package: package, catalog: catalog)
        self.pipeline = pipeline
        let project = self.project
        exportProgress = .init(fraction: 0, message: "Starting")
        exportTask = Task {
            defer { exportTask = nil; exportProgress = nil }
            do {
                lastExport = try await pipeline.export(project) { p in self.exportProgress = p }
            } catch is CancellationError {
            } catch { errorMessage = "Export failed: \(error)" }
        }
    }

    func cancelExport() { exportTask?.cancel() }

    func revealLastExport() {
        if let lastExport { NSWorkspace.shared.activateFileViewerSelecting([lastExport]) }
    }
}

/// Plays the presenter footage; the overlay follows `currentTime`.
@MainActor @Observable
final class Playback {
    let player: AVPlayer
    let duration: Double
    private(set) var currentTime: Double = 0
    private(set) var isPlaying = false
    @ObservationIgnored private var observer: Any?
    /// Called on every tick with the time, outside SwiftUI (drives the overlay).
    @ObservationIgnored var onTick: ((Double) -> Void)?

    init(url: URL, duration: Double) {
        player = AVPlayer(url: url)
        self.duration = duration
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.currentTime = t.seconds
                self.isPlaying = self.player.rate != 0
                self.onTick?(t.seconds)
            }
        }
    }

    func toggle() {
        if player.rate != 0 { player.pause() }
        else {
            if currentTime >= duration - 0.05 { seek(0) }
            player.play()
        }
        isPlaying = player.rate != 0
    }

    func seek(_ t: Double) {
        let time = CMTime(seconds: max(0, min(duration, t)), preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = time.seconds
        onTick?(time.seconds)
    }
}
