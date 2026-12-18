import AppKit
import ClipForgeCore
import Observation

/// Small pictures of every shot, drawn by the look itself in the background,
/// so the outline, filmstrip and Shorts show pictures instead of text.
@MainActor @Observable
final class ShotThumbnails {
    private(set) var images: [Shot.ID: NSImage] = [:]
    @ObservationIgnored private var key = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var renderer: TemplateRenderer?

    /// Renders thumbnails for `plan` (only when it changed), selected shot first.
    func refresh(project: Project, plan: FacelessPlan, look: Look, looks: LookCatalog, templates: TemplateCatalog,
                 package: ProjectPackage, aspect: AspectPreset, first: Shot.ID?) {
        var h = Hasher(); h.combine(plan.shots); h.combine(plan.voiceTrack?.duration); h.combine(look.id); h.combine(aspect)
        let k = h.finalize()
        guard k != key, let page = look.page, plan.voiceTrack != nil else { return }
        key = k
        task?.cancel()
        let keep = Set(plan.shots.map(\.id))
        images = images.filter { keep.contains($0.key) }
        let portrait = aspect == .portrait9x16 || aspect == .portrait4x5
        let format = RenderFormat(width: portrait ? 360 : 640, height: portrait ? 640 : 360, fps: 30)
        let params = FacelessExporter(package: package, templates: templates, looks: looks)
            .filmParams(plan: plan, project: project, look: look, aspect: aspect, format: format)
        let timings = plan.timings()
        var order = Array(plan.shots.indices)
        if let f = first, let i = plan.shots.firstIndex(where: { $0.id == f }) { order = Array(order[i...] + order[..<i]) }
        let ids = plan.shots.map(\.id)
        task = Task { [weak self] in
            guard let self else { return }
            if renderer?.format != format { renderer = TemplateRenderer(format: format) }
            guard let renderer else { return }
            do {
                _ = try await renderer.load(page: looks.folder(look.id).appendingPathComponent(page), servedFrom: looks.servedRoot(look.id),
                                            params: (JSONValue.object(params).foundation as? [String: Any]) ?? [:])
                for i in order where i < timings.count {
                    if Task.isCancelled || key != k { return }
                    let t = timings[i], len = t.end - t.start
                    // Late enough in the shot that its pop-ins are on screen.
                    let at = t.start + max(0.3, min(len * 0.75, len - 0.2))
                    let cg = try await renderer.frame(at: at)
                    images[ids[i]] = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                }
            } catch { FileHandle.standardError.write(Data("thumbnails: \(error)\n".utf8)) }
            // Done: let its WebKit page process go rather than keep it idle in memory.
            if key == k { self.renderer = nil }
        }
    }
}
