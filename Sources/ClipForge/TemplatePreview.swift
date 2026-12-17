import ClipForgeCore
import SwiftUI
import WebKit

/// Live, looping preview of one scene. The page is laid out at the export
/// size (CSS px = output px) and zoomed to fit, so it looks exactly like the
/// render.
struct TemplatePreview: NSViewRepresentable {
    let entry: URL
    let root: URL
    let params: [String: JSONValue]
    let format: RenderFormat
    let revision: Int

    func makeNSView(context: Context) -> PreviewWebView {
        let config = WKWebViewConfiguration()
        config.suppressesIncrementalRendering = true
        let view = PreviewWebView(frame: .zero, configuration: config)
        view.setValue(false, forKey: "drawsBackground")
        return view
    }

    func updateNSView(_ view: PreviewWebView, context: Context) {
        view.formatWidth = CGFloat(format.width)
        let enc = JSONEncoder(); enc.outputFormatting = .sortedKeys
        let json = (try? enc.encode(params)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let key = "\(entry.path)|\(json)|\(format.width)x\(format.height)|\(revision)"
        guard key != view.loadedKey else { return }
        view.loadedKey = key
        let controller = view.configuration.userContentController
        controller.removeAllUserScripts()
        controller.addUserScript(WKUserScript(source: "window.__params = \(json);",
                                              injectionTime: .atDocumentStart, forMainFrameOnly: true))
        view.loadFileURL(entry, allowingReadAccessTo: root)
    }
}

final class PreviewWebView: WKWebView {
    var loadedKey = ""
    var formatWidth: CGFloat = 1920 { didSet { needsLayout = true } }

    override func layout() {
        super.layout()
        if bounds.width > 0 { pageZoom = bounds.width / formatWidth }
    }

    // The preview is for looking at, not clicking.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
