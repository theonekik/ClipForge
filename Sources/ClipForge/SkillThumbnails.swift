import AppKit
import ClipForgeCore
import Observation

/// The final frame of each skill's showcase template, rendered once per launch
/// for the New Video gallery. One small off-screen renderer, released when done.
@MainActor @Observable
final class SkillThumbnails {
    private(set) var images: [String: NSImage] = [:]
    private var started = false

    func load(_ skills: [Skill], catalog: TemplateCatalog?) {
        guard !started, let catalog else { return }
        started = true
        Task {
            let renderer = TemplateRenderer(format: RenderFormat(width: 640, height: 360))
            for skill in skills where skill.isReady {
                guard let id = skill.thumbnailTemplate, let manifest = catalog.manifest(id) else { continue }
                var params = manifest.defaults
                params.merge((skill.style ?? ProjectStyle()).params) { _, new in new }
                params["safeTop"] = .number(0.05)
                params["safeBottom"] = .number(0.05)
                do {
                    let duration = try await renderer.load(template: catalog.entry(id), root: catalog.root,
                                                           params: params.mapValues(\.foundation), transparent: false)
                    let frame = try await renderer.frame(at: max(0, duration - 0.3))
                    images[skill.id] = NSImage(cgImage: frame, size: NSSize(width: frame.width, height: frame.height))
                } catch {
                    continue   // the card falls back to its symbol
                }
            }
        }
    }
}
