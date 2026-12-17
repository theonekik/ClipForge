import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Helpers shared by the Phase 0 spike executables.
public enum Spike {
    /// Runs `work` on the main actor inside a real AppKit run loop (WebKit
    /// needs one), then exits with 0 on success or 1 on error.
    @MainActor public static func run(_ work: @escaping @MainActor () async throws -> Void) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await work(); exit(0) }
            catch { FileHandle.standardError.write(Data("error: \(error)\n".utf8)); exit(1) }
        }
        app.run()
        exit(0)
    }

    /// Package root, found from the current directory.
    public static var root: URL { URL(fileURLWithPath: FileManager.default.currentDirectoryPath) }
    public static var templates: URL { root.appendingPathComponent("Templates") }
    public static var out: URL {
        let u = root.appendingPathComponent("out")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    public static func template(_ name: String) -> URL {
        templates.appendingPathComponent(name).appendingPathComponent("index.html")
    }

    public static func writePNG(_ image: CGImage, to url: URL) {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }

    /// Raw pixel bytes, for determinism checks.
    public static func pixels(_ image: CGImage) -> Data {
        guard let data = image.dataProvider?.data else { return Data() }
        return data as Data
    }

    public static func log(_ s: String) { print(s); fflush(stdout) }
}
