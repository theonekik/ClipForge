import Foundation

/// A template's `manifest.json`: what the inspector shows and the defaults.
public struct TemplateManifest: Codable, Hashable, Sendable, Identifiable {
    public struct Field: Codable, Hashable, Sendable, Identifiable {
        public enum Kind: String, Codable, Sendable { case text, longText, lines, number }
        public var key: String
        public var label: String
        public var kind: Kind
        public var help: String?
        public var id: String { key }
    }

    public var id: String
    public var name: String
    public var summary: String
    public var fields: [Field]
    public var defaults: [String: JSONValue]
    /// Which param is the scene's headline in lists.
    public var headline: String?
    /// "overlay" for layers drawn over footage; scene templates leave it out.
    public var role: String?

    public var isScene: Bool { role != "overlay" }
}

/// The templates shipped with the app (or found next to Package.swift in development).
public struct TemplateCatalog: Sendable {
    public let root: URL
    public let manifests: [TemplateManifest]

    public init(root: URL) throws {
        self.root = root
        let dirs = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        manifests = dirs.compactMap { dir in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("manifest.json")) else { return nil }
            return try? JSONDecoder().decode(TemplateManifest.self, from: data)
        }.sorted { $0.name < $1.name }
    }

    public func manifest(_ id: String) -> TemplateManifest? { manifests.first { $0.id == id } }

    /// Templates a scene can use (not overlays).
    public var sceneManifests: [TemplateManifest] { manifests.filter(\.isScene) }

    public func entry(_ id: String) -> URL {
        root.appendingPathComponent(id).appendingPathComponent("index.html")
    }

    /// Template source files whose content defines how a scene looks (for cache keys).
    public func sourceData(_ id: String) -> Data {
        var d = (try? Data(contentsOf: entry(id))) ?? Data()
        d.append((try? Data(contentsOf: root.appendingPathComponent("runtime/timeline.js"))) ?? Data())
        return d
    }

    /// App bundle's Templates, else the repository's (walking up from the executable or cwd).
    public static func locateRoot() -> URL? {
        let fm = FileManager.default
        if let r = Bundle.main.resourceURL?.appendingPathComponent("Templates"),
           fm.fileExists(atPath: r.appendingPathComponent("runtime").path) { return r }
        var candidates = [URL(fileURLWithPath: fm.currentDirectoryPath)]
        candidates.append(Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
        for start in candidates {
            var dir = start
            for _ in 0..<8 {
                let t = dir.appendingPathComponent("Templates")
                if fm.fileExists(atPath: t.appendingPathComponent("runtime").path) { return t }
                dir = dir.deletingLastPathComponent()
            }
        }
        return nil
    }
}
