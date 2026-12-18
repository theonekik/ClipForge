import Foundation

/// Finds and removes files ClipForge can make again: rendered pieces kept to
/// speed up re-exports, half-written files, Studio build leftovers and
/// temporary files. Never projects, narration (clips can cost money to make
/// again), finished exports or built looks.
public enum Cleanup {
    public struct Item: Sendable, Hashable {
        public enum Kind: String, Sendable, CaseIterable {
            case renderCache = "Rendered pieces (for faster re-exports)"
            case unfinished = "Unfinished files"
            case studio = "Studio build leftovers"
            case temporary = "Temporary files"
        }
        public var url: URL
        public var bytes: Int64
        public var kind: Kind
    }

    /// The folder new videos are saved in.
    public static var projectsFolder: URL {
        FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("ClipForge")
    }

    /// Every `.clipforge` package in the projects folder, plus `extra`.
    public static func projects(extra: [URL] = []) -> [URL] {
        let found = ((try? FileManager.default.contentsOfDirectory(at: projectsFolder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "clipforge" }
        return Array(Set((found + extra).map(\.standardizedFileURL))).sorted { $0.path < $1.path }
    }

    /// What can be removed. `skipCache` keeps one project's rendered pieces
    /// (the one open or exporting); `building` keeps looks still being built.
    public static func find(projects: [URL], skipCache: Set<URL> = [], building: Set<String> = []) -> [Item] {
        let fm = FileManager.default
        var items: [Item] = []
        func add(_ url: URL, _ kind: Item.Kind) {
            let b = size(of: url)
            if b > 0 || fm.fileExists(atPath: url.path) { items.append(Item(url: url, bytes: b, kind: kind)) }
        }
        for url in projects {
            let pkg = ProjectPackage(url: url)
            let cache = url.appendingPathComponent("cache")
            if !skipCache.contains(url.standardizedFileURL), fm.fileExists(atPath: cache.path) {
                add(cache, .renderCache)
            }
            for f in (try? fm.contentsOfDirectory(at: pkg.exports, includingPropertiesForKeys: nil)) ?? []
            where f.lastPathComponent.contains(".partial") {
                add(f, .unfinished)
            }
        }
        // Studio: check stills and logs of built looks; folders of builds that never finished.
        let looks = LookCatalog.userRoot
        for dir in (try? fm.contentsOfDirectory(at: looks, includingPropertiesForKeys: nil)) ?? [] {
            guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                  !building.contains(dir.lastPathComponent) else { continue }
            if !fm.fileExists(atPath: dir.appendingPathComponent("look.json").path) {
                add(dir, .studio)
                continue
            }
            for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            where f.lastPathComponent == "check" || f.lastPathComponent.hasPrefix("studio-log-") {
                add(f, .studio)
            }
        }
        // Temporary files ClipForge made, older than an hour (newer ones may be in use).
        let hourAgo = Date().addingTimeInterval(-3600)
        for f in (try? fm.contentsOfDirectory(at: fm.temporaryDirectory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let n = f.lastPathComponent
            guard n.hasPrefix("cf-") || n.hasPrefix("clipforge-") else { continue }
            if let d = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, d > hourAgo { continue }
            add(f, .temporary)
        }
        return items
    }

    /// Removes the items; returns the bytes freed.
    @discardableResult
    public static func remove(_ items: [Item]) -> Int64 {
        var freed: Int64 = 0
        for item in items where (try? FileManager.default.removeItem(at: item.url)) != nil { freed += item.bytes }
        return freed
    }

    /// Bytes on disk of a file or folder.
    public static func size(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isDirectoryKey]
        guard let v = try? url.resourceValues(forKeys: keys) else { return 0 }
        if v.isDirectory != true { return Int64(v.totalFileAllocatedSize ?? 0) }
        var total: Int64 = 0
        let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys))
        while let f = e?.nextObject() as? URL {
            total += Int64((try? f.resourceValues(forKeys: keys))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    public static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
