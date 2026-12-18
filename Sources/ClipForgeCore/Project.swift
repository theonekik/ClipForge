import CoreGraphics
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
    public var array: [JSONValue]? { if case .array(let a) = self { a } else { nil } }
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

    public var params: [String: JSONValue] {
        ["background": .string(background), "ink": .string(ink), "accent": .string(accent), "muted": .string(muted)]
    }
}

/// Which voice narrates the project: a speech engine from Settings and one of
/// its voices (nil = the engine's default voice).
public struct VoiceChoice: Codable, Hashable, Sendable {
    public var engine: String
    public var voice: String?

    public init(engine: String, voice: String? = nil) { self.engine = engine; self.voice = voice }

    public static let standard = VoiceChoice(engine: "edge")

    public var label: String { voice.map { "\(engine) · \($0)" } ?? engine }

    public func label(in settings: AppSettings) -> String {
        let engine = settings.engine(self.engine)
        let name = engine?.name ?? self.engine
        return "\(name) · \(VoiceOption.displayName(voice ?? engine?.defaultVoice ?? "default voice"))"
    }

    private enum CodingKeys: String, CodingKey { case engine, voice, provider, name }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let engine = try c.decodeIfPresent(String.self, forKey: .engine) {
            self.engine = engine
            voice = try c.decodeIfPresent(String.self, forKey: .voice)
        } else {
            // Projects from before configurable engines: {provider: apple|fishAudio, name}.
            let provider = try c.decode(String.self, forKey: .provider)
            engine = provider == "fishAudio" ? "fish" : provider
            voice = try c.decodeIfPresent(String.self, forKey: .name)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(engine, forKey: .engine)
        try c.encodeIfPresent(voice, forKey: .voice)
    }
}

/// Narration generated for a scene, with what it was generated from so a
/// changed script or voice is detected as stale.
public struct Narration: Codable, Hashable, Sendable {
    public var file: String          // relative to the package's media folder
    public var duration: Double
    public var sourceText: String
    /// The voice that was asked for (staleness is judged against this).
    public var voice: VoiceChoice
    /// The voice that actually spoke, when a fallback engine was used.
    public var spokenBy: VoiceChoice?
    /// Why the requested voice was not used.
    public var fallbackReason: String?

    public init(file: String, duration: Double, sourceText: String, voice: VoiceChoice,
                spokenBy: VoiceChoice? = nil, fallbackReason: String? = nil) {
        self.file = file; self.duration = duration; self.sourceText = sourceText; self.voice = voice
        self.spokenBy = spokenBy; self.fallbackReason = fallbackReason
    }

    public var usedFallback: Bool { spokenBy != nil && spokenBy != voice }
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
        // A clip another voice spoke is out of date: one voice throughout.
        return n.sourceText == script && n.voice == voice && !n.usedFallback
    }
}

public enum ProjectKind: String, Codable, Sendable { case explainer, talkingHead, faceless }

/// A word the presenter said, with its time in the footage.
public struct TimedWord: Codable, Hashable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double
    public init(text: String, start: Double, end: Double) { self.text = text; self.start = start; self.end = end }
}

/// The presenter video of a talking-head project.
public struct Footage: Codable, Hashable, Sendable {
    public var file: String            // in the package's media folder
    public var originalName: String
    public var duration: Double
    public var width: Int
    public var height: Int
    public var words: [TimedWord]
    /// The speaker's head (with hair and some room) as [left, top, right,
    /// bottom] fractions of the upright footage frame; nil until located.
    public var face: [Double]?
    public init(file: String, originalName: String, duration: Double, width: Int, height: Int, words: [TimedWord] = []) {
        self.file = file; self.originalName = originalName; self.duration = duration
        self.width = width; self.height = height; self.words = words
    }
    public var transcript: String { words.map(\.text).joined(separator: " ") }

    /// Corrects the transcript: replaces `words[range]` with the words of
    /// `text`. With the same word count each word keeps its timing; otherwise
    /// the span's time is shared out by word length.
    public mutating func replaceWords(_ range: Range<Int>, with text: String) {
        guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= words.count else { return }
        let new = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let old = Array(words[range])
        if new.count == old.count {
            for (i, t) in new.enumerated() { words[range.lowerBound + i].text = t }
            return
        }
        guard !new.isEmpty else { words.removeSubrange(range); return }
        let start = old[0].start, end = old[old.count - 1].end
        let weights = new.map { Double(max(1, $0.count)) }, total = weights.reduce(0, +)
        var t = start, timed: [TimedWord] = []
        for (word, w) in zip(new, weights) {
            let d = (end - start) * w / total
            timed.append(TimedWord(text: word, start: t, end: t + d))
            t += d
        }
        words.replaceSubrange(range, with: timed)
    }
}

public struct CaptionSettings: Codable, Hashable, Sendable {
    public enum Style: String, Codable, CaseIterable, Sendable {
        case pop, clean, off
        public var label: String {
            switch self {
            case .pop: "Bold, word by word"
            case .clean: "Clean subtitles"
            case .off: "No captions"
            }
        }
    }
    public enum Position: String, Codable, CaseIterable, Sendable {
        case low, middle
        public var label: String { self == .low ? "Bottom" : "Middle" }
    }
    public var style: Style = .pop
    public var position: Position = .low
    public init(style: Style = .pop, position: Position = .low) { self.style = style; self.position = position }
}

/// How footage fills the output frame.
/// The motion language for a whole video: one personality, so every move
/// comes from the same hand (see docs/motion-design.md).
public enum MotionStyle: String, Codable, CaseIterable, Sendable {
    case premium, corporate, playful, energetic
    public var label: String {
        switch self {
        case .premium: "Premium: calm, elegant"
        case .corporate: "Clean: crisp, professional"
        case .playful: "Playful: bouncy"
        case .energetic: "Energetic: fast, punchy"
        }
    }
}

public enum Framing: String, Codable, CaseIterable, Sendable {
    /// Fill when footage and output share an orientation, otherwise fit.
    case auto
    /// Crop to fill the frame.
    case fill
    /// Show the whole picture over a blurred, enlarged copy of itself.
    case fit
    public var label: String {
        switch self {
        case .auto: "Automatic"
        case .fill: "Fill (crop)"
        case .fit: "Fit with blurred background"
        }
    }

    /// Whether to fit `footage` (upright size) into `output`.
    public func fits(footage: CGSize, output: CGSize) -> Bool {
        switch self {
        case .fill: false
        case .fit: true
        case .auto: (footage.width > footage.height) != (output.width > output.height)
        }
    }
}

/// A graphic shown over the footage for a stretch of time.
public struct Beat: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case lowerThird, callout, stat, checklist, keyword, zoom, cover
        public var label: String {
            switch self {
            case .cover: "Cover scene"
            case .lowerThird: "Lower third"
            case .callout: "Callout"
            case .stat: "Stat card"
            case .checklist: "Checklist"
            case .keyword: "Keyword pop"
            case .zoom: "Punch-in zoom"
            }
        }
        public var icon: String {
            switch self {
            case .lowerThird: "person.text.rectangle"
            case .callout: "text.bubble"
            case .stat: "number"
            case .checklist: "checklist"
            case .keyword: "textformat.size"
            case .zoom: "plus.magnifyingglass"
            case .cover: "rectangle.inset.filled"
            }
        }
        /// Editable text fields for this kind (checklist items and zoom scale
        /// have their own editors).
        public var fields: [(key: String, label: String)] {
            switch self {
            case .lowerThird: [("name", "Name"), ("role", "Role")]
            case .callout: [("text", "Text"), ("emoji", "Emoji")]
            case .stat: [("value", "Number"), ("prefix", "Before"), ("suffix", "After"), ("label", "Label")]
            case .checklist: [("title", "Title")]
            case .keyword: [("text", "Text"), ("emoji", "Emoji")]
            case .zoom, .cover: []
            }
        }
        /// Zooms change the footage, not the graphics layer, and may overlap
        /// other graphics.
        public var isFootageEffect: Bool { self == .zoom }
    }
    public var id: UUID
    public var kind: Kind
    public var start: Double
    public var duration: Double
    public var params: [String: JSONValue]
    public init(id: UUID = UUID(), kind: Kind, start: Double, duration: Double, params: [String: JSONValue]) {
        self.id = id; self.kind = kind; self.start = start; self.duration = duration; self.params = params
    }
    public var end: Double { start + duration }

    public var headline: String {
        switch kind {
        case .lowerThird: params["name"]?.string ?? "Lower third"
        case .callout: params["text"]?.string ?? "Callout"
        case .stat:
            "\(params["prefix"]?.string ?? "")\(params["value"]?.number.map { String(format: "%g", $0) } ?? "")\(params["suffix"]?.string ?? "") \(params["label"]?.string ?? "")"
        case .checklist:
            "\(params["title"]?.string.map { $0.isEmpty ? "" : $0 + ": " } ?? "")\(checklistItems.map(\.text).joined(separator: " · "))"
        case .keyword: [params["emoji"]?.string, params["text"]?.string].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        case .zoom: String(format: "%.0f%%", (params["scale"]?.number ?? 1.15) * 100)
        case .cover:
            [params["title"]?.string, params["text"]?.string,
             params["value"]?.number.map { "\(params["prefix"]?.string ?? "")\(String(format: "%g", $0))\(params["suffix"]?.string ?? "")" },
             params["label"]?.string,
             coverItems.isEmpty ? nil : coverItems.map(\.text).joined(separator: " · ")]
                .compactMap { $0 }.filter { !$0.isEmpty }.first ?? coverLayout.label
        }
    }

    /// What a cover scene shows.
    public enum CoverLayout: String, CaseIterable, Sendable {
        case number, compare, steps, statement
        public var label: String {
            switch self {
            case .number: "One number"
            case .compare: "Comparison bars"
            case .steps: "Steps"
            case .statement: "Statement"
            }
        }
    }
    public var coverLayout: CoverLayout { params["layout"]?.string.flatMap(CoverLayout.init) ?? .statement }

    /// A cover's items: steps (text) or bars (text and value), each with the
    /// time it lands.
    public var coverItems: [(text: String, value: Double?, at: Double)] {
        guard case .array(let list)? = params["items"] else { return [] }
        return list.enumerated().compactMap { i, v in
            guard case .object(let o) = v, let text = o["text"]?.string ?? o["label"]?.string else { return nil }
            return (text, o["value"]?.number, o["at"]?.number ?? start + 0.8 + Double(i) * 1.2)
        }
    }

    public static func coverItemsParam(_ items: [(text: String, value: Double?, at: Double)]) -> JSONValue {
        .array(items.map { it in
            var o: [String: JSONValue] = ["text": .string(it.text), "label": .string(it.text), "at": .number(it.at)]
            if let v = it.value { o["value"] = .number(v) }
            return .object(o)
        })
    }

    /// Checklist items and when each is said.
    public var checklistItems: [(text: String, at: Double)] {
        guard case .array(let list)? = params["items"] else { return [] }
        return list.enumerated().compactMap { i, v in
            if case .object(let o) = v, let text = o["text"]?.string {
                return (text, o["at"]?.number ?? start + Double(i) * 1.5)
            }
            return v.string.map { ($0, start + Double(i) * 1.5) }
        }
    }

    public static func checklistParams(title: String, items: [(text: String, at: Double)]) -> [String: JSONValue] {
        ["title": .string(title),
         "items": .array(items.map { .object(["text": .string($0.text), "at": .number($0.at)]) })]
    }
}

public struct Project: Codable, Hashable, Sendable {
    public var version: Int = 2
    public var title: String
    public var kind: ProjectKind
    /// The skill the project was made with.
    public var skill: String?
    public var aspect: AspectPreset
    public var fps: Int
    public var style: ProjectStyle
    public var voice: VoiceChoice
    public var scenes: [VideoScene]
    public var footage: Footage?
    public var captions: CaptionSettings
    public var beats: [Beat]
    public var framing: Framing = .auto
    public var motion: MotionStyle = .corporate
    /// Talking-head editing rhythm: how the camera moves between graphics.
    public var cutStyle: CutStyle = .calm
    /// Talking-head: cut out the speaker's long pauses when exporting.
    public var tightenPauses = false
    /// The shapes this video is made in. The first is the one being edited
    /// (`aspect` follows it); export makes every one.
    public var formats: [AspectPreset] = []
    /// Faceless videos: script chapters, voice track, shots, look and sound.
    public var faceless: FacelessPlan?

    public init(title: String, kind: ProjectKind = .explainer, skill: String? = nil,
                aspect: AspectPreset = .landscape16x9, fps: Int = 30,
                style: ProjectStyle = .init(), voice: VoiceChoice = .standard, scenes: [VideoScene] = [],
                footage: Footage? = nil, captions: CaptionSettings = .init(), beats: [Beat] = []) {
        self.title = title; self.kind = kind; self.skill = skill; self.aspect = aspect; self.fps = fps
        self.style = style; self.voice = voice; self.scenes = scenes
        self.footage = footage; self.captions = captions; self.beats = beats
    }

    private enum CodingKeys: String, CodingKey {
        case version, title, kind, skill, aspect, fps, style, voice, scenes, footage, captions, beats, framing, motion
        case formats, faceless, cutStyle, tightenPauses
    }

    /// Reads version 1 files too (no kind, skill, footage, captions or beats).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decode(String.self, forKey: .title)
        kind = try c.decodeIfPresent(ProjectKind.self, forKey: .kind) ?? .explainer
        skill = try c.decodeIfPresent(String.self, forKey: .skill)
        aspect = try c.decode(AspectPreset.self, forKey: .aspect)
        fps = try c.decode(Int.self, forKey: .fps)
        style = try c.decode(ProjectStyle.self, forKey: .style)
        voice = try c.decode(VoiceChoice.self, forKey: .voice)
        scenes = try c.decodeIfPresent([VideoScene].self, forKey: .scenes) ?? []
        footage = try c.decodeIfPresent(Footage.self, forKey: .footage)
        captions = try c.decodeIfPresent(CaptionSettings.self, forKey: .captions) ?? .init()
        beats = try c.decodeIfPresent([Beat].self, forKey: .beats) ?? []
        framing = try c.decodeIfPresent(Framing.self, forKey: .framing) ?? .auto
        motion = try c.decodeIfPresent(MotionStyle.self, forKey: .motion) ?? .corporate
        formats = try c.decodeIfPresent([AspectPreset].self, forKey: .formats) ?? []
        faceless = try c.decodeIfPresent(FacelessPlan.self, forKey: .faceless)
        cutStyle = try c.decodeIfPresent(CutStyle.self, forKey: .cutStyle) ?? .calm
        tightenPauses = try c.decodeIfPresent(Bool.self, forKey: .tightenPauses) ?? false
    }

    /// The shapes to export: `formats`, or the current aspect for older projects.
    public var exportFormats: [AspectPreset] { formats.isEmpty ? [aspect] : formats }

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

/// How a talking-head video is cut: where the camera punches in and how.
public enum CutStyle: String, Codable, CaseIterable, Sendable {
    /// A gentle punch-in on the questions the speaker asks.
    case calm
    /// A hard cut in or out every few seconds, on sentence starts (Shorts and Reels).
    case punchy
    /// A slow push-in through each idea, like a documentary interview.
    case documentary
    /// No camera moves.
    case still

    public var label: String {
        switch self {
        case .calm: "Calm: zoom on questions"
        case .punchy: "Punchy: cut in and out"
        case .documentary: "Documentary: slow push-ins"
        case .still: "Still: no camera moves"
        }
    }
}
