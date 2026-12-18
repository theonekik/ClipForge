import Foundation

/// A project on disk: a `.clipforge` folder.
///
///     MyVideo.clipforge/
///       project.json      scenes, style, voice
///       media/            narration and imported media
///       cache/scenes/     rendered scene clips by content hash (rebuildable)
///       exports/
public struct ProjectPackage: Sendable, Hashable {
    public let url: URL

    public init(url: URL) { self.url = url }

    public var projectFile: URL { url.appendingPathComponent("project.json") }
    public var media: URL { url.appendingPathComponent("media") }
    public var sceneCache: URL { url.appendingPathComponent("cache/scenes") }
    public var exports: URL { url.appendingPathComponent("exports") }

    public static func create(at url: URL, project: Project) throws -> ProjectPackage {
        let p = ProjectPackage(url: url)
        try p.ensureFolders()
        try p.save(project)
        return p
    }

    public func ensureFolders() throws {
        for d in [url, media, sceneCache, exports] {
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
    }

    public func load() throws -> Project {
        try JSONDecoder().decode(Project.self, from: Data(contentsOf: projectFile))
    }

    /// Atomic write, stable key order so the file diffs cleanly.
    public func save(_ project: Project) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(project).write(to: projectFile, options: .atomic)
    }

    /// Media files no scene, voice track, footage or music refers to.
    public func unusedMedia(keeping project: Project) -> [URL] {
        var used = Set(project.scenes.compactMap { $0.narration?.file })
        if let track = project.faceless?.voiceTrack { used.insert(track.file); used.formUnion(track.paragraphFiles) }
        if let footage = project.footage { used.insert(footage.file) }
        if let music = project.faceless?.sound.music, !music.hasPrefix("/") { used.insert(music) }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: media.path)) ?? []
        return files.filter { !used.contains($0) && !$0.hasPrefix(".") }.map { media.appendingPathComponent($0) }
    }

    /// Removes media files no scene refers to.
    public func pruneMedia(keeping project: Project) {
        var used = Set(project.scenes.compactMap { $0.narration?.file })
        if let track = project.faceless?.voiceTrack { used.insert(track.file); used.formUnion(track.paragraphFiles) }
        if let footage = project.footage { used.insert(footage.file) }
        if let music = project.faceless?.sound.music, !music.hasPrefix("/") { used.insert(music) }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: media.path)) ?? []
        for f in files where !used.contains(f) {
            try? FileManager.default.removeItem(at: media.appendingPathComponent(f))
        }
    }
}
