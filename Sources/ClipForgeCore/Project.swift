import Foundation

/// A JSON value, so template parameters stay open-ended but Codable.
public enum JSONValue: Codable, Hashable, Sendable {
    case string(String), number(Double), bool(Bool), array([JSONValue]), object([String: JSONValue]), null

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        case .null: try c.encodeNil()
        }
    }

    /// Plain Foundation value, for JSONSerialization and the web view.
    public var foundation: Any {
        switch self {
        case .string(let s): s
        case .number(let n): n
        case .bool(let b): b
        case .array(let a): a.map(\.foundation)
        case .object(let o): o.mapValues(\.foundation)
        case .null: NSNull()
        }
    }

    public var string: String? { if case .string(let s) = self { s } else { nil } }
    public var number: Double? { if case .number(let n) = self { n } else { nil } }
    public var lines: [String]? {
        if case .array(let a) = self { a.compactMap(\.string) } else { nil }
    }
}

/// Output shapes for the platforms ClipForge targets. Short side is 1080 px.
public enum AspectPreset: String, Codable, CaseIterable, Sendable, Identifiable {
    case landscape16x9, portrait9x16, square1x1, portrait4x5
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .landscape16x9: "16:9 · YouTube"
        case .portrait9x16: "9:16 · Shorts, Reels, TikTok"
        case .square1x1: "1:1 · Square"
        case .portrait4x5: "4:5 · Feed"
        }
    }

    public var shortLabel: String {
        switch self {
        case .landscape16x9: "16:9"
        case .portrait9x16: "9:16"
        case .square1x1: "1:1"
        case .portrait4x5: "4:5"
        }
    }

    public func format(fps: Int) -> RenderFormat {
        switch self {
        case .landscape16x9: RenderFormat(width: 1920, height: 1080, fps: fps)
        case .portrait9x16: RenderFormat(width: 1080, height: 1920, fps: fps)
        case .square1x1: RenderFormat(width: 1080, height: 1080, fps: fps)
        case .portrait4x5: RenderFormat(width: 1080, height: 1350, fps: fps)
        }
    }

    /// Platform UI overlap to keep text out of (fractions of height), after the
    /// wrapped-video skill: Shorts/Reels/TikTok cover the top 12% and bottom 18%.
    public var safeArea: (top: Double, bottom: Double) {
        self == .portrait9x16 ? (0.12, 0.18) : (0.05, 0.05)
    }
}

/// One colour system per project ("colour comes from the subject").
public struct ProjectStyle: Codable, Hashable, Sendable {
    public var background: String
    public var ink: String
    public var accent: String
    public var muted: String

    public init(background: String = "#F4F1EA", ink: String = "#1C1B19",
                accent: String = "#D2452C", muted: String = "#8A867D") {
        self.background = background; self.ink = ink; self.accent = accent; self.muted = muted
    }

    var params: [String: JSONValue] {
        ["background": .string(background), "ink": .string(ink), "accent": .string(accent), "muted": .string(muted)]
    }
}

/// Which voice narrates the project.
public struct VoiceChoice: Codable, Hashable, Sendable {
    public enum Provider: String, Codable, Sendable { case apple, fishAudio }
    public var provider: Provider
    /// Apple: a `say` voice name (nil = system voice). Fish Audio: the voice title.
    public var name: String?

    public init(provider: Provider, name: String? = nil) { self.provider = provider; self.name = name }

    public static let appleDefault = VoiceChoice(provider: .apple)
    public var label: String {
        switch provider {
        case .apple: "Apple · \(name ?? "System voice")"
        case .fishAudio: "Fish Audio · \(name ?? "?")"
        }
    }
}

/// Narration generated for a scene, with what it was generated from so a
/// changed script or voice is detected as stale.
public struct Narration: Codable, Hashable, Sendable {
    public var file: String          // relative to the package's media folder
    public var duration: Double
    public var sourceText: String
    public var voice: VoiceChoice
}

public struct VideoScene: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var template: String
    public var params: [String: JSONValue]
    public var script: String
    public var narration: Narration?
    /// Minimum seconds on screen when there is no narration.
    public var minDuration: Double?

    public init(id: UUID = UUID(), template: String, params: [String: JSONValue] = [:],
                script: String = "", narration: Narration? = nil, minDuration: Double? = nil) {
        self.id = id; self.template = template; self.params = params; self.script = script
        self.narration = narration; self.minDuration = minDuration
    }

    public func narrationIsCurrent(voice: VoiceChoice) -> Bool {
        guard let n = narration else { return script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return n.sourceText == script && n.voice == voice
    }
}

public struct Project: Codable, Hashable, Sendable {
    public var version: Int = 1
    public var title: String
    public var aspect: AspectPreset
    public var fps: Int
    public var style: ProjectStyle
    public var voice: VoiceChoice
    public var scenes: [VideoScene]

    public init(title: String, aspect: AspectPreset = .landscape16x9, fps: Int = 30,
                style: ProjectStyle = .init(), voice: VoiceChoice = .appleDefault, scenes: [VideoScene] = []) {
        self.title = title; self.aspect = aspect; self.fps = fps; self.style = style
        self.voice = voice; self.scenes = scenes
    }

    public var format: RenderFormat { aspect.format(fps: fps) }

    /// Parameters a template receives: its defaults, then the project style and
    /// safe area, then the scene's own values.
    public func effectiveParams(for scene: VideoScene, manifest: TemplateManifest?) -> [String: JSONValue] {
        var p = manifest?.defaults ?? [:]
        p.merge(style.params) { _, new in new }
        p["safeTop"] = .number(aspect.safeArea.top)
        p["safeBottom"] = .number(aspect.safeArea.bottom)
        p.merge(scene.params) { _, new in new }
        return p
    }

    /// A starter explainer so a new project opens with something to look at.
    public static func sample(title: String = "Untitled") -> Project {
        Project(title: title, scenes: [
            VideoScene(template: "kinetic-title", params: [
                "kicker": .string("How it works"), "title": .string("Every frame, on demand"),
                "subtitle": .string("One idea, drawn the same way every time."),
            ], script: "Most explainer videos look like slides. This one is a film."),
            VideoScene(template: "diagram-reveal", params: [
                "title": .string("From script to film"),
                "nodes": .array([.string("Script"), .string("Storyboard"), .string("Scenes"), .string("Export")]),
            ], script: "You write the script. ClipForge turns it into scenes, and renders every frame on your Mac."),
            VideoScene(template: "big-number", params: [
                "value": .number(7), "suffix": .string("×"), "label": .string("faster than realtime"),
                "context": .string("1080p rendering on an M4"),
            ], script: "A one minute video renders in about nine seconds."),
            VideoScene(template: "end-card", params: [
                "name": .string("ClipForge"), "cta": .string("Make your first explainer"),
                "detail": .string("Local-first · model-agnostic"),
            ], script: "Make your first explainer today."),
        ])
    }
}
