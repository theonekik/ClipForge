import Foundation

/// A creative skill, after the reference repository's skills: what kind of
/// video it makes, which templates it may use, and the rules the models follow.
/// Each lives in `Skills/<id>/skill.json`, so new skills can be added as files.
public struct Skill: Codable, Hashable, Sendable, Identifiable {
    public enum Mode: String, Codable, Sendable { case explainer, talkingHead }
    public enum Status: String, Codable, Sendable { case ready, soon }

    public var id: String
    public var name: String
    public var summary: String
    public var icon: String
    public var mode: Mode
    public var status: Status
    public var defaultAspect: AspectPreset
    public var templates: [String]
    public var rules: [String]
    public var examplePrompt: String?
    public var style: ProjectStyle?
    /// The template whose final frame shows this skill's look in the gallery.
    public var thumbnail: String?
    public var thumbnailTemplate: String? {
        thumbnail ?? templates.first { $0 != "end-card" } ?? templates.first
    }

    public var isReady: Bool { status == .ready }
}

public struct SkillCatalog: Sendable {
    public let skills: [Skill]

    /// Display order: ready skills in a fixed order, then the ones still to come.
    static let order = ["explainer", "talking-head", "diagram", "whiteboard", "data-story", "isometric", "repo-launch"]

    public init(root: URL) {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        let all = dirs.compactMap { dir -> Skill? in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("skill.json")) else { return nil }
            return try? JSONDecoder().decode(Skill.self, from: data)
        }
        skills = all.sorted {
            ($0.isReady ? 0 : 1, Self.order.firstIndex(of: $0.id) ?? 99, $0.name)
                < ($1.isReady ? 0 : 1, Self.order.firstIndex(of: $1.id) ?? 99, $1.name)
        }
    }

    public func skill(_ id: String) -> Skill? { skills.first { $0.id == id } }

    /// `Skills` next to `Templates` (in the app bundle or the repository).
    public static func locateRoot() -> URL? {
        guard let templates = TemplateCatalog.locateRoot() else { return nil }
        let root = templates.deletingLastPathComponent().appendingPathComponent("Skills")
        return FileManager.default.fileExists(atPath: root.path) ? root : nil
    }
}
