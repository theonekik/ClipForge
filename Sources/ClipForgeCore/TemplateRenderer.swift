import AppKit
import UniformTypeIdentifiers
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
    private let pages = PageSchemeHandler()

    public init(format: RenderFormat) {
        self.format = format
        let config = WKWebViewConfiguration()
        config.suppressesIncrementalRendering = true
        config.setURLSchemeHandler(pages, forURLScheme: PageSchemeHandler.scheme)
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

    /// Loads a page served from `root` as if `root` were a web server's top
    /// folder, so absolute paths (`/core/lib.js`) and ES modules resolve. This
    /// is how Lemo-Opuscar pages and Studio films are loaded. `query` reaches
    /// the page as `location.search`.
    @discardableResult
    public func load(page: URL, servedFrom root: URL, query: String? = nil, params: [String: Any] = [:],
                     transparent: Bool = false, timeout: Duration = .seconds(60)) async throws -> Double {
        pages.root = root.standardizedFileURL
        let relative = page.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count)
        var components = URLComponents()
        components.scheme = PageSchemeHandler.scheme
        components.host = "page"
        components.path = relative.hasPrefix("/") ? String(relative) : "/" + relative
        if let query, !query.isEmpty { components.query = query }
        guard let url = components.url else { throw RenderError.templateNotReady("bad page path \(page.path)") }
        return try await open(url, isFile: false, root: root, params: params, transparent: transparent, timeout: timeout)
    }

    /// Loads a template and returns its duration in seconds.
    @discardableResult
    public func load(template: URL, root: URL, params: [String: Any], transparent: Bool) async throws -> Double {
        try await open(template, isFile: true, root: root, params: params, transparent: transparent, timeout: .seconds(2))
    }

    private func open(_ url: URL, isFile: Bool, root: URL, params: [String: Any], transparent: Bool,
                      timeout: Duration) async throws -> Double {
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

        crashed = false
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            navigation = c
            if isFile { webView.loadFileURL(url, allowingReadAccessTo: root) }
            else { webView.load(URLRequest(url: url)) }
        }
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if try await evaluate(Self.readyProbe) == 1 {
                guard let d = try await evaluate("window.__duration") else {
                    throw RenderError.templateNotReady("no __duration")
                }
                return d
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        let pageError = try await evaluateString("window.__error || 'no error reported'")
        throw RenderError.templateNotReady("\(url.path): \(pageError ?? "?")")
    }

    /// True once the page is ready under either contract. ClipForge templates
    /// set `__ready`/`__seek`/`__duration`; Lemo-Opuscar pages set `READY`,
    /// `render(t)` and `DUR`, which are mapped onto ClipForge's names here.
    static let readyProbe = """
        (function () {
          if (window.__ready === true) return 1;
          if (window.READY === true && typeof window.render === 'function') {
            window.__seek = function (t) { window.render(t); return 0; };
            window.__duration = Number(window.DUR) || 0;
            window.__ready = true;
            return 1;
          }
          return 0;
        })()
        """

    /// The page's sound and cue events (`window.EV`, Lemo contract), if any.
    public func events() async throws -> [[String: Any]] {
        let json = try await evaluateString("JSON.stringify(window.EV || [])") ?? "[]"
        return (try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]]) ?? []
    }

    /// Every on-screen text at `t` with its box (`window.TEXTS`, Lemo
    /// contract), for the reading-time and safe-zone checks. Empty when the
    /// page doesn't report text.
    public func texts(at t: Double) async throws -> [[String: Any]] {
        let json = try await evaluateString("JSON.stringify(typeof window.TEXTS === 'function' ? window.TEXTS(\(t)) : [])") ?? "[]"
        return (try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]]) ?? []
    }

    /// A page's key for the frame at `t` (`window.__frameKey`), or nil. Two
    /// times with the same key draw the same pixels, so the frame is reused.
    public func frameKey(at t: Double) async throws -> String? {
        try await evaluateString("typeof window.__frameKey === 'function' ? String(window.__frameKey(\(t))) : null")
    }

    /// Moves the page to `t` in one round trip: asks its frame key and seeks
    /// only when the key differs from `lastKey`. `same` means the picture
    /// hasn't changed, so the last snapshot can be reused.
    public func step(to t: Double, lastKey: String?) async throws -> (key: String?, same: Bool) {
        let last = lastKey.map { "'" + $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") + "'" } ?? "null"
        let js = "(function(t,last){var k=typeof window.__frameKey==='function'?String(window.__frameKey(t)):null;"
            + "if(k!==null&&k===last)return '='+k;window.__seek(t);return k===null?'':'+'+k;})(\(t),\(last))"
        let r = try await evaluateString(js) ?? ""
        if r.hasPrefix("=") { return (String(r.dropFirst()), true) }
        return (r.isEmpty ? nil : String(r.dropFirst()), false)
    }

    /// The page as it is drawn now.
    public func snapshot() async throws -> CGImage {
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

    /// True once WebKit's page process has died (usually memory pressure).
    /// The page is gone: load it again before drawing more frames.
    public private(set) var crashed = false

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        crashed = true
        navigation?.resume(throwing: RenderError.javaScript("the page's process stopped")); navigation = nil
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


/// Serves files under one folder at `cfpage://page/…`, so a page can use
/// absolute paths and ES modules, which `file://` loads refuse.
final class PageSchemeHandler: NSObject, WKURLSchemeHandler, @unchecked Sendable {
    static let scheme = "cfpage"
    var root = URL(fileURLWithPath: "/nonexistent")

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let path = url.path.removingPercentEncoding ?? url.path
        let file = root.appendingPathComponent(String(path.drop { $0 == "/" })).standardizedFileURL
        guard file.path.hasPrefix(root.path), let data = try? Data(contentsOf: file) else {
            let response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
            task.didReceive(response); task.didReceive(Data()); task.didFinish()
            return
        }
        let mime = Self.mime(for: file)
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
            "Content-Type": mime, "Content-Length": String(data.count), "Access-Control-Allow-Origin": "*",
        ])!
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}

    static func mime(for file: URL) -> String {
        switch file.pathExtension.lowercased() {
        case "js", "mjs": return "text/javascript"
        case "json": return "application/json"
        case "html", "htm": return "text/html"
        case "css": return "text/css"
        case "wasm": return "application/wasm"
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        case "woff2": return "font/woff2"
        default:
            return UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        }
    }
}
