import ClipForgeCore
import SwiftUI

/// Live, looping preview of one scene. Frames come from the same off-screen
/// renderer the export uses, so the preview matches the video exactly
/// (an on-screen web view scaled to fit lays templates out differently).
struct TemplatePreview: NSViewRepresentable {
    let entry: URL
    let root: URL
    let params: [String: JSONValue]
    let format: RenderFormat
    let revision: Int

    func makeNSView(context: Context) -> RenderedFrameView {
        let view = RenderedFrameView()
        view.loops = true
        return view
    }

    func updateNSView(_ view: RenderedFrameView, context: Context) {
        view.show(entry: entry, root: root, params: params, format: format, transparent: false, revision: revision)
    }
}

/// Shows frames of a template rendered by `TemplateRenderer`. Either loops the
/// template on its own (scene preview) or shows whatever time it is given
/// (talking-head overlay, following the video player). Seeks are coalesced:
/// only the latest requested time is rendered.
final class RenderedFrameView: NSView {
    var loops = false
    private var renderer: TemplateRenderer?
    private var loadedKey = ""
    private var duration: Double = 0
    private var ready = false
    private var wanted: Double?
    private var rendering = false
    private var loopTimer: Timer?
    private var loopStart = Date()
    private var loadTask: Task<Void, Never>?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.contentsGravity = .resizeAspect
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(entry: URL, root: URL, params: [String: JSONValue], format: RenderFormat,
              transparent: Bool, revision: Int = 0, at time: Double = 0) {
        let enc = JSONEncoder(); enc.outputFormatting = .sortedKeys
        let json = (try? enc.encode(params)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let key = "\(entry.path)|\(json)|\(format.width)x\(format.height)|\(transparent)|\(revision)"
        guard key != loadedKey else { return }
        loadedKey = key
        ready = false
        loopTimer?.invalidate(); loopTimer = nil
        loadTask?.cancel()
        let foundation = (JSONValue.object(params).foundation as? [String: Any]) ?? [:]
        loadTask = Task { [weak self] in
            guard let self else { return }
            if renderer == nil || renderer?.format != format { renderer = TemplateRenderer(format: format) }
            guard let renderer else { return }
            do {
                let d = try await renderer.load(template: entry, root: root, params: foundation, transparent: transparent)
                guard !Task.isCancelled, key == loadedKey else { return }
                duration = d
                ready = true
                if loops { startLoop() } else { seek(wanted ?? time) }
            } catch {
                FileHandle.standardError.write("preview: \(error)\n".data(using: .utf8)!)
            }
        }
    }

    /// Shows the frame at `t` (coalesced with other pending seeks).
    func seek(_ t: Double) {
        wanted = t
        guard ready, !rendering, let renderer else { return }
        rendering = true
        Task { [weak self] in
            guard let self else { return }
            while let t = wanted {
                wanted = nil
                if let image = try? await renderer.frame(at: min(max(0, t), duration)) {
                    CATransaction.begin(); CATransaction.setDisableActions(true)
                    layer?.contents = image
                    CATransaction.commit()
                }
            }
            rendering = false
        }
    }

    private func startLoop() {
        loopStart = Date()
        loopTimer?.invalidate()
        loopTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.duration > 0 else { return }
                // Play the scene, hold its last frame for a second, repeat.
                let t = Date().timeIntervalSince(self.loopStart).truncatingRemainder(dividingBy: self.duration + 1)
                self.seek(min(t, self.duration))
            }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { loopTimer?.invalidate(); loopTimer = nil; loadTask?.cancel() }
        else if ready && loops && loopTimer == nil { startLoop() }
    }
}
