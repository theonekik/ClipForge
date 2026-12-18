import Foundation

/// Styles you add or take away: import any style skill (a zip or a folder
/// with a SKILL.md), and hide the ones you don't want in the gallery.
public enum StyleLibrary {
    /// Where imported skills live, one folder each.
    public static var importedRoot: URL { Studio.sources.appendingPathComponent("imported") }
    static var hiddenFile: URL { Studio.sources.deletingLastPathComponent().appendingPathComponent("hidden-styles.json") }

    public struct Report: Sendable {
        public var added: [String] = []
        public var replaced: [String] = []
        /// Colour-grade files (.cube) that came with the skills, kept with them.
        public var luts: [String] = []
        public var skipped: [String] = []
        public var description: String {
            var parts: [String] = []
            if !added.isEmpty { parts.append("Added \(added.joined(separator: ", "))") }
            if !replaced.isEmpty { parts.append("Updated \(replaced.joined(separator: ", "))") }
            if !luts.isEmpty { parts.append("\(luts.count) colour grade file\(luts.count == 1 ? "" : "s") kept with them") }
            if !skipped.isEmpty { parts.append("Skipped \(skipped.joined(separator: "; "))") }
            return parts.isEmpty ? "No style skills found (a style skill is a folder with a SKILL.md)." : parts.joined(separator: ". ") + "."
        }
    }

    /// Imports every style skill in `url`: a .zip (zips inside it are opened
    /// too), a skill folder, or a folder of skills. Nothing in them is run.
    public static func importStyles(from url: URL) throws -> Report {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("clipforge-import-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        var root = url
        if url.pathExtension.lowercased() == "zip" {
            root = work.appendingPathComponent("unpacked")
            try unzip(url, into: root)
        }
        // Zips inside (packs of skills, a skill shipped zipped inside a bundle): two levels deep.
        for _ in 0..<2 {
            for zip in files(in: root).filter({ $0.pathExtension.lowercased() == "zip" }) {
                let into = zip.deletingPathExtension()
                if fm.fileExists(atPath: into.path) { continue }
                try? unzip(zip, into: into)
            }
            if root == url { break }   // never unpack inside the user's own folder
        }

        var report = Report()
        try fm.createDirectory(at: importedRoot, withIntermediateDirectories: true)
        var seen = Set<String>()
        for skill in files(in: root).filter({ $0.lastPathComponent == "SKILL.md" }).map({ $0.deletingLastPathComponent() }) {
            let text = (try? String(contentsOf: skill.appendingPathComponent("SKILL.md"), encoding: .utf8)) ?? ""
            let name = Studio.frontMatter(text, "name") ?? skill.lastPathComponent
            let slug = slugify(name)
            guard !slug.isEmpty, seen.insert(slug).inserted else { continue }
            let to = importedRoot.appendingPathComponent(slug)
            let existed = fm.fileExists(atPath: to.path)
            if existed { try fm.removeItem(at: to) }
            try copySkill(skill, to: to)
            existed ? report.replaced.append(Studio.pretty(name)) : report.added.append(Studio.pretty(name))
            report.luts += files(in: to).filter { $0.pathExtension.lowercased() == "cube" }.map(\.lastPathComponent)
            unhide("imported/\(slug)")
        }
        return report
    }

    /// Takes a style out of the gallery. Imported ones go to the Trash; the
    /// built-in libraries' ones are hidden (they come back with Restore).
    public static func remove(_ style: Studio.Style) throws {
        if style.id.hasPrefix("imported/") {
            try FileManager.default.trashItem(at: style.folder, resultingItemURL: nil)
        } else {
            var h = hidden(); h.insert(style.id); try save(h)
        }
    }

    public static func hidden() -> Set<String> {
        guard let data = try? Data(contentsOf: hiddenFile),
              let list = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(list)
    }

    public static func restoreHidden() throws { try save([]) }

    static func unhide(_ id: String) {
        var h = hidden()
        if h.remove(id) != nil { try? save(h) }
    }

    private static func save(_ h: Set<String>) throws {
        try FileManager.default.createDirectory(at: hiddenFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(h.sorted()).write(to: hiddenFile, options: .atomic)
    }

    /// Imported skills, read the same way as the libraries' skill folders.
    static func importedStyles() -> [Studio.Style] {
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(at: importedRoot, includingPropertiesForKeys: nil)) ?? []).compactMap { dir in
            let guide = dir.appendingPathComponent("SKILL.md")
            guard let text = try? String(contentsOf: guide, encoding: .utf8) else { return nil }
            return Studio.Style(id: "imported/\(dir.lastPathComponent)",
                                name: Studio.frontMatter(text, "name").map(Studio.pretty) ?? Studio.pretty(dir.lastPathComponent),
                                category: "Imported",
                                summary: String((Studio.frontMatter(text, "description") ?? "").prefix(220)),
                                source: "imported", guide: guide, folder: dir, poster: poster(in: dir))
        }
    }

    /// A picture that shows the style, if the skill ships one.
    static func poster(in dir: URL, anyPicture: Bool = false) -> URL? {
        let pictures = files(in: dir).filter { ["jpg", "jpeg", "png", "webp"].contains($0.pathExtension.lowercased()) }
        let named = ["poster", "cover", "preview", "thumbnail", "thumb", "hero", "example", "sample"]
        if let hit = pictures.first(where: { p in named.contains { p.deletingPathExtension().lastPathComponent.lowercased().contains($0) } }) {
            return hit
        }
        guard anyPicture else { return nil }
        // Otherwise the biggest picture it ships (likely an example frame, not an icon).
        return pictures.max { size($0) < size($1) }.flatMap { size($0) > 40_000 ? $0 : nil }
    }

    private static func size(_ url: URL) -> Int { (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }

    static func slugify(_ s: String) -> String {
        s.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }.reduce(into: "") { r, c in
            if c == "-", r.last == "-" { return }; r.append(c)
        }.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    /// Copies a skill folder without its git history, installed packages or caches.
    private static func copySkill(_ from: URL, to: URL) throws {
        let fm = FileManager.default
        try fm.copyItem(at: from, to: to)
        for junk in files(in: to, includeDirectories: true) where
            [".git", "node_modules", "__pycache__", ".venv", "__MACOSX", ".DS_Store"].contains(junk.lastPathComponent) {
            try? fm.removeItem(at: junk)
        }
    }

    private static func unzip(_ zip: URL, into: URL) throws {
        try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-x", "-k", zip.path, into.path]
        try p.run(); p.waitUntilExit()
        if p.terminationStatus != 0 { throw CocoaError(.fileReadCorruptFile) }
        try? FileManager.default.removeItem(at: into.appendingPathComponent("__MACOSX"))
    }

    static func files(in dir: URL, includeDirectories: Bool = false) -> [URL] {
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isDirectoryKey],
                                                     options: [.skipsPackageDescendants]) else { return [] }
        var out: [URL] = []
        for case let u as URL in e {
            let name = u.lastPathComponent
            if name == ".git" || name == "node_modules" || name == "__MACOSX" { e.skipDescendants(); if includeDirectories { out.append(u) }; continue }
            let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if !isDir || includeDirectories { out.append(u) }
        }
        return out
    }
}
