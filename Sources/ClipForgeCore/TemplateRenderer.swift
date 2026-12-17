import AppKit
import WebKit

/// Output frame geometry in pixels.
public struct RenderFormat: Sendable, Equatable {
    public var width: Int
    public var height: Int
    public var fps: Int

    public init(width: Int, height: Int, fps: Int = 30) {
        self.width = width; self.height = height; self.fps = fps
    }

    public static let landscape1080 = RenderFormat(width: 1920, height: 1080)
    public static let portrait1080 = RenderFormat(width: 1080, height: 1920)
    public static let landscape4K = RenderFormat(width: 3840, height: 2160)
}

public enum RenderError: Error, CustomStringConvertible {
    case templateNotReady(String)
    case snapshotFailed(String)
    case javaScript(String)

    public var description: String {
        switch self {
        case .templateNotReady(let s): "template not ready: \(s)"
        case .snapshotFailed(let s): "snapshot failed: \(s)"
        case .javaScript(let s): "javascript: \(s)"
        }
    }
}

/// Renders a ClipForge HTML template frame by frame in one reused, off-screen
/// WKWebView. One CSS pixel equals one output pixel: the view is sized in
/// points and zoomed by 1/backingScale so the snapshot comes back at exactly
/// `format.width × format.height`.
@MainActor
public final class TemplateRenderer: NSObject, WKNavigationDelegate {
    public private(set) var format: RenderFormat
    private let window: NSWindow
    private let webView: WKWebView
    private var navigation: CheckedContinuation<Void, Error>?

    public init(format: RenderFormat) {
        self.format = format
        let config = WKWebViewConfiguration()
        config.suppressesIncrementalRendering = true
        webView = WKWebView(frame: .zero, configuration: config)
        window = NSWindow(contentRect: .zero, styleMask: [.borderless],
                          backing: .buffered, defer: false)
        super.init()
        webView.navigationDelegate = self
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = webView
        resize(to: format)
        // Far outside every screen, but ordered in so WebKit keeps painting.
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderBack(nil)
    }

    /// Take the hidden window off screen with the renderer, or it outlives it.
    isolated deinit {
        webView.navigationDelegate = nil
        window.orderOut(nil)
        window.close()
    }

    private var scale: CGFloat { window.backingScaleFactor }

    public func resize(to format: RenderFormat) {
        self.format = format
        let size = NSSize(width: CGFloat(format.width) / scale, height: CGFloat(format.height) / scale)
        window.setContentSize(size)
        webView.frame = NSRect(origin: .zero, size: size)
        webView.pageZoom = 1 / scale
    }

    /// Loads a template and returns its duration in seconds.
    @discardableResult
    public func load(template: URL, root: URL, params: [String: Any], transparent: Bool) async throws -> Double {
        var params = params
        params["transparent"] = transparent
        let json = String(data: try JSONSerialization.data(withJSONObject: params), encoding: .utf8)!
        let controller = webView.configuration.userContentController
        controller.removeAllUserScripts()
        controller.addUserScript(WKUserScript(
            source: "window.__hostDriven = true; window.__params = \(json);"
                + "window.addEventListener('error', e => { window.__error = String(e.message) + ' @' + e.lineno; });",
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        webView.underPageBackgroundColor = transparent ? .clear : .white
        webView.setValue(!transparent, forKey: "drawsBackground")

        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            navigation = c
            webView.loadFileURL(template, allowingReadAccessTo: root)
        }
        for _ in 0..<200 {
            if try await evaluate("window.__ready === true ? 1 : 0") == 1 {
                guard let d = try await evaluate("window.__duration") else {
                    throw RenderError.templateNotReady("no __duration")
                }
                return d
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        let pageError = try await evaluateString("window.__error || 'no error reported'")
        throw RenderError.templateNotReady("\(template.path): \(pageError ?? "?")")
    }

    /// Seeks the template to `seconds` and returns that frame.
    public func frame(at seconds: Double) async throws -> CGImage {
        _ = try await evaluate("window.__seek(\(seconds))")
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = true
        let image: NSImage = try await withCheckedThrowingContinuation { c in
            webView.takeSnapshot(with: config) { image, error in
                if let image { c.resume(returning: image) }
                else { c.resume(throwing: RenderError.snapshotFailed(error?.localizedDescription ?? "nil")) }
            }
        }
        var rect = NSRect(x: 0, y: 0, width: format.width, height: format.height)
        guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
            throw RenderError.snapshotFailed("no CGImage")
        }
        return cg
    }

    /// Evaluates JavaScript; returns the result when it is a number.
    private func evaluate(_ js: String) async throws -> Double? {
        try await withCheckedThrowingContinuation { c in
            webView.evaluateJavaScript(js) { value, error in
                if let error { c.resume(throwing: RenderError.javaScript(error.localizedDescription)) }
                else { c.resume(returning: (value as? NSNumber)?.doubleValue) }
            }
        }
    }

    private func evaluateString(_ js: String) async throws -> String? {
        try await withCheckedThrowingContinuation { c in
            webView.evaluateJavaScript(js) { value, error in
                if let error { c.resume(throwing: RenderError.javaScript(error.localizedDescription)) }
                else { c.resume(returning: value as? String) }
            }
        }
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        self.navigation?.resume(); self.navigation = nil
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        self.navigation?.resume(throwing: error); self.navigation = nil
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        self.navigation?.resume(throwing: error); self.navigation = nil
    }
}
