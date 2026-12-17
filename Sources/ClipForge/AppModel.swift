import AppKit
import ClipForgeCore
import Observation
import SwiftUI

/// The open project and everything the window does with it.
@MainActor @Observable
final class AppModel {
    private(set) var package: ProjectPackage?
    var project: Project { didSet { if project != oldValue { scheduleSave() } } }
    let catalog: TemplateCatalog?
    var selection: VideoScene.ID?
    var voices: [VoiceChoice] = [.appleDefault]
    var narrating: Set<VideoScene.ID> = []
    var exportProgress: ExportPipeline.Progress?
    var lastExport: URL?
    var errorMessage: String?
    var showSafeArea = true
    /// Bumped to restart the preview from the beginning.
    var previewRevision = 0

    private var saveTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var pipeline: ExportPipeline?
    private static let lastProjectKey = "lastProjectPath"

    init() {
        catalog = TemplateCatalog.locateRoot().flatMap { try? TemplateCatalog(root: $0) }
        project = .sample()
        if catalog == nil { errorMessage = "ClipForge could not find its templates." }

        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "--project"), i + 1 < args.count {
            open(URL(fileURLWithPath: args[i + 1]))
        } else if let path = UserDefaults.standard.string(forKey: Self.lastProjectKey),
                  FileManager.default.fileExists(atPath: path) {
            open(URL(fileURLWithPath: path))
        } else {
            let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
            create(at: movies.appendingPathComponent("ClipForge/Untitled.clipforge"))
        }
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

    private func adopt(_ pkg: ProjectPackage, _ project: Project) {
        saveNow()
        package = pkg
        pipeline = nil
        self.project = project
        selection = project.scenes.first?.id
        lastExport = nil
        UserDefaults.standard.set(pkg.url.path, forKey: Self.lastProjectKey)
        NSDocumentController.shared.noteNewRecentDocumentURL(pkg.url)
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
        voices = await Narrator.availableVoices()
        if !voices.contains(project.voice) { voices.append(project.voice) }
    }

    func narrate(_ id: VideoScene.ID) async {
        guard let package, let i = project.scenes.firstIndex(where: { $0.id == id }) else { return }
        let text = project.scenes[i].script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { project.scenes[i].narration = nil; return }
        narrating.insert(id)
        defer { narrating.remove(id) }
        do {
            let narration = try await Narrator(voice: project.voice).narrate(project.scenes[i].script, into: package)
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

    // MARK: Export

    var isExporting: Bool { exportTask != nil }

    func export() {
        guard let package, let catalog, exportTask == nil else { return }
        saveNow()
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
