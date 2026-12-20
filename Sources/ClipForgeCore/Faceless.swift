import CryptoKit
import Foundation

// MARK: - Model

/// A chapter of a faceless script: a title and the narration under it.
/// Long videos have several; a Short usually has one.
public struct Chapter: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var text: String
    public init(id: UUID = UUID(), title: String, text: String) { self.id = id; self.title = title; self.text = text }
}

/// One shot: a stretch of the voice track, from one word to the word before
/// the next shot. Its time comes from the words, so a re-narration moves it.
public struct Shot: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    /// Index of the first word in the voice track.
    public var firstWord: Int
    /// For a templates look: which template draws it.
    public var template: String?
    /// What the look draws: fields of the template, or free fields for a film look.
    public var params: [String: JSONValue]
    /// Per-format changes, keyed by `AspectPreset.rawValue`.
    public var overrides: [String: [String: JSONValue]]

    public init(id: UUID = UUID(), firstWord: Int, template: String? = nil, params: [String: JSONValue] = [:],
                overrides: [String: [String: JSONValue]] = [:]) {
        self.id = id; self.firstWord = firstWord; self.template = template; self.params = params; self.overrides = overrides
    }

    public func params(for aspect: AspectPreset) -> [String: JSONValue] {
        params.merging(overrides[aspect.rawValue] ?? [:]) { _, new in new }
    }
}

/// Music and sound effects for a faceless video.
public struct SoundSettings: Codable, Hashable, Sendable {
    /// A file in the music library, or nil for none.
    public var music: String?
    /// Music level under the voice, in dB relative to the voice.
    public var musicLevel: Double = -18
    public var effects: Bool = true
    /// How effects are placed; nil keeps the look's own cut and chapter sounds.
    public var design: SoundDesign?
    /// Integrated loudness target of the master (YouTube and Shorts: −14 LUFS).
    public var loudness: Double = -14
    public init(music: String? = nil, musicLevel: Double = -18, effects: Bool = true, loudness: Double = -14) {
        self.music = music; self.musicLevel = musicLevel; self.effects = effects; self.loudness = loudness
    }
}

/// Everything a faceless project adds to `Project`.
public struct FacelessPlan: Codable, Hashable, Sendable {
    public var look: String
    public var chapters: [Chapter]
    public var voiceTrack: VoiceTrack?
    public var shots: [Shot]
    public var sound: SoundSettings
    /// Seconds the picture holds after the last word.
    public var tail: Double = 0.9
    /// A Studio look being built for this video; it uses `look` until then.
    public var pendingLook: PendingLook?

    public struct PendingLook: Codable, Hashable, Sendable {
        public enum State: String, Codable, Sendable { case building, ready, failed }
        public var styleID: String
        public var styleName: String
        public var lookID: String
        public var state: State
        public var message: String?
        public init(styleID: String, styleName: String, lookID: String, state: State = .building, message: String? = nil) {
            self.styleID = styleID; self.styleName = styleName; self.lookID = lookID; self.state = state; self.message = message
        }
    }

    public init(look: String, chapters: [Chapter], voiceTrack: VoiceTrack? = nil, shots: [Shot] = [],
                sound: SoundSettings = .init()) {
        self.look = look; self.chapters = chapters; self.voiceTrack = voiceTrack; self.shots = shots; self.sound = sound
    }

    /// The narration as the voice track reads it: chapter texts, paragraphs
    /// kept, chapters separated by a blank line.
    public var script: String { chapters.map(\.text).joined(separator: "\n\n") }

    public var voiceIsCurrent: Bool {
        guard let track = voiceTrack else { return false }
        return track.script == script
    }

    public var duration: Double { (voiceTrack?.duration ?? 0) + tail }

    /// Start and end time of each shot. The first shot starts at 0; each cut
    /// lands `lead` seconds before its first word, so the picture changes as
    /// the word begins.
    public func timings(lead: Double = 0.08) -> [(start: Double, end: Double)] {
        guard let words = voiceTrack?.words, !words.isEmpty else { return [] }
        let starts = shots.enumerated().map { i, s in
            i == 0 ? 0 : max(0, words[min(s.firstWord, words.count - 1)].start - lead)
        }
        return starts.enumerated().map { i, s in (s, i + 1 < starts.count ? starts[i + 1] : duration) }
    }

    /// Words spoken in each shot.
    public func words(of index: Int) -> ArraySlice<VoiceTrack.Word> {
        guard let words = voiceTrack?.words, index < shots.count else { return [] }
        let a = shots[index].firstWord, b = index + 1 < shots.count ? shots[index + 1].firstWord : words.count
        return words[min(a, words.count)..<min(max(a, b), words.count)]
    }

    /// Which chapter each paragraph of the voice track belongs to.
    public var chapterOfParagraph: [Int] {
        var map: [Int] = []
        for (ci, c) in chapters.enumerated() {
            map += Array(repeating: ci, count: VoiceTrackBuilder.paragraphs(c.text).count)
        }
        return map
    }

    /// Shot ranges per chapter, for rendering and caching a chapter at a time.
    public var shotsByChapter: [Range<Int>] {
        guard let words = voiceTrack?.words else { return [] }
        let map = chapterOfParagraph
        let chapterOf = shots.map { s -> Int in
            let p = words.indices.contains(s.firstWord) ? words[s.firstWord].paragraph : 0
            return p < map.count ? map[p] : (map.last ?? 0)
        }
        var ranges: [Range<Int>] = [], start = 0
        for i in 1...max(1, shots.count) where i == shots.count || chapterOf[i] != chapterOf[i - 1] {
            ranges.append(start..<i); start = i
        }
        return shots.isEmpty ? [] : ranges
    }

    /// Splits a pasted script into chapters at lines that start with "## " or
    /// "Chapter …:"; without such lines the whole script is one chapter.
    public static func chapters(from script: String, defaultTitle: String = "Main") -> [Chapter] {
        var chapters: [Chapter] = [], title: String? = nil, body: [String] = []
        func flush() {
            let text = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { chapters.append(Chapter(title: title ?? defaultTitle, text: text)) }
            body = []
        }
        for line in script.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("## ") || t.range(of: #"^Chapter\s+\d+\s*[:.-]"#, options: .regularExpression) != nil {
                flush(); title = t.hasPrefix("## ") ? String(t.dropFirst(3)) : t
            } else if t.hasPrefix("# ") || t.hasPrefix("TITLE:") {
                continue   // a document title, not narration
            } else { body.append(line) }
        }
        flush()
        return chapters
    }
}

// MARK: - Shot planning

/// Cuts the voice track into shots. Each shot is a phrase: it breaks at
/// sentence ends, commas and pauses, then merges or splits phrases until each
/// runs between the look's shortest and longest shot. Story reels cut about
/// every second; long explainers hold 3–6 s.
public enum ShotPlanner {
    public static func plan(_ track: VoiceTrack, minSeconds: Double, maxSeconds: Double) -> [Shot] {
        let w = track.words
        guard !w.isEmpty else { return [] }
        // Phrase boundaries: index of the first word of each phrase.
        var phrases: [Int] = [0]
        for i in 1..<w.count {
            let prev = w[i - 1]
            let punct = prev.text.last.map { ".?!,;:—".contains($0) } ?? false
            let pause = w[i].start - prev.end > 0.28
            let paragraph = w[i].paragraph != prev.paragraph
            if punct || pause || paragraph { phrases.append(i) }
        }
        func start(_ i: Int) -> Double { i >= w.count ? track.duration : w[i].start }
        // Merge phrases shorter than minSeconds into the next one (never across paragraphs).
        var cuts: [Int] = []
        var k = 0
        while k < phrases.count {
            let a = phrases[k]
            var b = k + 1 < phrases.count ? phrases[k + 1] : w.count
            var j = k + 1
            while start(b) - start(a) < minSeconds, j < phrases.count,
                  b < w.count, w[b].paragraph == w[a].paragraph {
                j += 1
                b = j < phrases.count ? phrases[j] : w.count
            }
            cuts.append(a)
            k = j
        }
        // Split shots longer than maxSeconds at the word nearest the middle, repeatedly.
        var result: [Int] = []
        for (n, a) in cuts.enumerated() {
            let b = n + 1 < cuts.count ? cuts[n + 1] : w.count
            result += split(a, b, w: w, end: track.duration, maxSeconds: maxSeconds)
        }
        return result.map { Shot(firstWord: $0) }
    }

    private static func split(_ a: Int, _ b: Int, w: [VoiceTrack.Word], end: Double, maxSeconds: Double) -> [Int] {
        let t0 = w[a].start, t1 = b < w.count ? w[b].start : end
        guard t1 - t0 > maxSeconds, b - a >= 2 else { return [a] }
        let mid = (t0 + t1) / 2
        // Cut nearest the middle, but never right after a glue word ("a letter
        // to | a stranger"); a cut after punctuation counts as a little nearer.
        func cost(_ i: Int) -> Double {
            let prev = w[i - 1].text
            if FacelessCaptions.glue.contains(VoiceTrackBuilder.normalize(prev)) { return .infinity }
            let punct = prev.last.map { ",;:—".contains($0) } ?? false
            return abs(w[i].start - mid) - (punct ? 0.6 : 0)
        }
        var best = a + 1
        for i in (a + 1)..<b where cost(i) < cost(best) { best = i }
        if cost(best) == .infinity {
            best = a + 1
            for i in (a + 1)..<b where abs(w[i].start - mid) < abs(w[best].start - mid) { best = i }
        }
        return split(a, best, w: w, end: end, maxSeconds: maxSeconds) + split(best, b, w: w, end: end, maxSeconds: maxSeconds)
    }
}

// MARK: - Looks

/// A faceless look: how the pictures are drawn. A `film` look is one page
/// that draws the whole video from the shot list at any time t (three.js,
/// Canvas or HTML); a `templates` look draws each shot with one of
/// ClipForge's scene templates. Each lives in `Looks/<id>/look.json`.
public struct Look: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case film, templates }
    public enum Mode: String, Codable, Sendable { case quick, studio }

    public var id: String
    public var name: String
    public var summary: String
    public var category: String
    public var kind: Kind
    public var mode: Mode
    /// Film looks: the page, relative to the look's folder.
    public var page: String?
    /// Templates looks: the templates a shot may use.
    public var templates: [String]?
    public var defaultFormats: [AspectPreset]
    /// Shot length range in seconds, per orientation.
    public var shotSeconds: [String: [Double]]
    public var style: ProjectStyle?
    public var captions: CaptionSettings?
    /// Sound on every cut ("pop", "whoosh", "tick", or none) and at chapter starts.
    public var cutSound: String?
    public var chapterSound: String?
    /// The made-on-Mac music bed this look starts with ("warm", "curious", …).
    public var music: String?
    /// Rules for the writing and planning models.
    public var rules: [String]
    /// What each shot's params mean, for the planning model.
    public var shotFields: [String: String]?
    /// Optional renderer contract for locally prepared looks. Older looks decode unchanged.
    public var preparedRenderer: String? = nil

    public func shotRange(for aspect: AspectPreset) -> (min: Double, max: Double) {
        let key = aspect == .landscape16x9 ? "landscape" : "portrait"
        let r = shotSeconds[key] ?? shotSeconds["any"] ?? [1.2, 4]
        return (r.first ?? 1.2, r.count > 1 ? r[1] : 4)
    }
}

public struct LookCatalog: Sendable {
    /// The built-in looks folder.
    public let root: URL
    public let looks: [Look]
    /// Each look's folder (built-in looks, then looks made in Studio).
    private let folders: [String: URL]

    /// Built-in looks from `root`, plus the looks you made in Studio
    /// (~/Library/Application Support/ClipForge/Looks), which win on a clash.
    public init(root: URL, includeUser: Bool = true) {
        self.root = root
        var found: [String: (Look, URL)] = [:]
        for r in [root] + (includeUser ? [Self.userRoot] : []) {
            let dirs = (try? FileManager.default.contentsOfDirectory(at: r, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            for dir in dirs {
                guard let data = try? Data(contentsOf: dir.appendingPathComponent("look.json")) else { continue }
                do { let l = try JSONDecoder().decode(Look.self, from: data); found[l.id] = (l, dir) }
                catch { FileHandle.standardError.write(Data("look \(dir.lastPathComponent): \(error)\n".utf8)) }
            }
        }
        looks = found.values.map(\.0).sorted { ($0.mode == .quick ? 0 : 1, $0.name) < ($1.mode == .quick ? 0 : 1, $1.name) }
        folders = found.mapValues(\.1)
    }

    /// Where Studio writes the looks it makes.
    public static var userRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ClipForge/Looks")
    }

    public func look(_ id: String) -> Look? { looks.first { $0.id == id } }
    /// The look new faceless videos start with (Kiran's choice: Cutout tale).
    public static let defaultLookID = "cutout-tale"
    public var defaultLook: Look? { look(Self.defaultLookID) ?? looks.first }
    public func folder(_ id: String) -> URL { folders[id] ?? root.appendingPathComponent(id) }
    /// The look's card picture, if it has one.
    public func poster(_ id: String) -> URL? {
        ["poster.png", "poster.jpg"].map { folder(id).appendingPathComponent($0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }
    /// The folder a look's page is served from (its looks folder's parent), so
    /// `/Looks/<id>/…` and relative paths both resolve.
    public func servedRoot(_ id: String) -> URL { folder(id).deletingLastPathComponent().deletingLastPathComponent() }

    /// `Looks` next to `Templates` (in the app bundle or the repository).
    public static func locateRoot() -> URL? {
        guard let templates = TemplateCatalog.locateRoot() else { return nil }
        let root = templates.deletingLastPathComponent().appendingPathComponent("Looks")
        return FileManager.default.fileExists(atPath: root.path) ? root : nil
    }

    /// Every file in a look's folder, for cache keys.
    public func sourceData(_ id: String) -> Data {
        var d = Data()
        let folder = self.folder(id)
        let files = (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { ["html", "js", "json", "css"].contains($0.pathExtension) }
            .sorted { $0.path < $1.path }
        for f in files { d.append((try? Data(contentsOf: f)) ?? Data()) }
        return d
    }
}

// MARK: - Hashing

enum ContentHash {
    static func key(_ parts: [Data]) -> String {
        var h = SHA256()
        for p in parts { h.update(data: p) }
        return h.finalize().prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    static func json<T: Encodable>(_ value: T) -> Data {
        let enc = JSONEncoder(); enc.outputFormatting = .sortedKeys
        return (try? enc.encode(value)) ?? Data()
    }
}
