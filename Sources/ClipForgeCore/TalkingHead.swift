import AVFoundation
import CryptoKit
import Foundation

/// Talking-head videos: the presenter's footage, captions from the on-device
/// transcript, and graphics ("beats") timed to what is said.
public enum TalkingHead {
    // MARK: Import

    /// Copies the video into the project (an instant clone on APFS) and reads its shape.
    public static func importFootage(_ source: URL, into package: ProjectPackage) async throws -> Footage {
        try package.ensureFolders()
        let name = "footage-\(UUID().uuidString.prefix(8)).\(source.pathExtension.isEmpty ? "mov" : source.pathExtension)"
        let dest = package.media.appendingPathComponent(name)
        try FileManager.default.copyItem(at: source, to: dest)
        let asset = AVURLAsset(url: dest)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            try? FileManager.default.removeItem(at: dest)
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "That file has no video track."])
        }
        let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
        let shown = size.applying(transform)
        return Footage(file: name, originalName: source.lastPathComponent,
                       duration: try await asset.load(.duration).seconds,
                       width: Int(abs(shown.width)), height: Int(abs(shown.height)))
    }

    // MARK: Overlay parameters

    /// Everything the overlay template needs to draw any moment of the video.
    public static func overlayParams(_ project: Project) -> [String: JSONValue] {
        let maxChars = switch project.aspect {
        case .portrait9x16: 20
        case .square1x1, .portrait4x5: 26
        case .landscape16x9: 38
        }
        let cues = CaptionBuilder.cues(project.footage?.words ?? [], maxChars: maxChars)
        let captions: [JSONValue] = cues.map { cue in
            .object(["s": .number(cue.start), "e": .number(cue.end),
                     "words": .array(cue.words.map { .object(["t": .string($0.text), "s": .number($0.start), "e": .number($0.end)]) })])
        }
        let beats: [JSONValue] = project.beats.filter { !$0.kind.isFootageEffect }.sorted { $0.start < $1.start }.map { b in
            var o = b.params
            o["kind"] = .string(b.kind.rawValue); o["s"] = .number(b.start); o["e"] = .number(b.end)
            return .object(o)
        }
        return [
            "duration": .number(project.footage?.duration ?? 1),
            "captions": .array(captions), "beats": .array(beats),
            "captionStyle": .string(project.captions.style.rawValue),
            "captionPosition": .string(project.captions.position.rawValue),
            "accent": .string(project.style.accent), "ink": .string(project.style.ink),
            "safeTop": .number(project.aspect.safeArea.top), "safeBottom": .number(project.aspect.safeArea.bottom),
        ]
    }

    // MARK: Graphics suggestions

    /// Asks the planning model for graphics timed to the transcript; without a
    /// ready model, falls back to simple rules (a lower third, and a stat card
    /// for each number the presenter says).
    public static func suggestBeats(for project: Project, skill: Skill?, model: ModelProfile?,
                                    speaker: String? = nil) async throws -> (beats: [Beat], usedModel: Bool, note: String?) {
        guard let footage = project.footage, !footage.words.isEmpty else { return ([], false, "No transcript yet.") }
        guard let model, model.isReady, let endpoint = model.endpoint else {
            return (heuristicBeats(footage, speaker: speaker), false, "No model is ready for scene planning; used built-in rules.")
        }
        let lines = sentences(footage.words).map { String(format: "[%.1f] %@", $0.start, $0.text) }.joined(separator: "\n")
        let system = """
        You add on-screen graphics to a talking-head video. You are given the transcript with start times in seconds.
        Rules:
        \((skill?.rules ?? []).map { "- \($0)" }.joined(separator: "\n"))
        Graphic kinds:
        - lowerThird: {"kind":"lowerThird","start":s,"duration":d,"name":"…","role":"…"}
        - callout: {"kind":"callout","start":s,"duration":d,"text":"1 to 4 words"}
        - stat: {"kind":"stat","start":s,"duration":d,"value":number,"prefix":"","suffix":"%","label":"what it measures"}
        - checklist: {"kind":"checklist","start":s,"title":"2 to 4 words","items":[{"text":"2 to 5 words","at":seconds}]}
          Use when the speaker lists steps or tips ("first… second… finally"). Start it at the first item; each "at" is when that item is said.
        - keyword: {"kind":"keyword","start":s,"duration":d,"text":"1 to 3 words","emoji":"one emoji or empty"}
          A big word for the single most important idea of a section. At most one every 20 seconds.
        - zoom: {"kind":"zoom","start":s,"duration":d,"scale":1.15}
          A punch-in on the speaker for emphasis: a question, a surprising line, a key claim. 1 to 3 seconds,
          scale 1.1 to 1.25, 2 to 4 per minute. Zooms may overlap other graphics.
        Callouts may also have "emoji" (one emoji that fits the words, or empty).
        Durations are 3 to 5 seconds unless stated. Start each graphic when its words are spoken.
        Callout text restates the speaker's point in their own words; never invent claims.
        When the speaker says a meaningful figure (a percentage, amount or count), show it as a stat.
        Only add a lowerThird if a speaker name is given.
        Reply with JSON only: {"beats":[…]}
        """
        let user = "Video length: \(String(format: "%.1f", footage.duration)) s. Speaker name: \(speaker ?? "unknown — leave name empty").\nTranscript:\n\(lines)"
        let client = ModelClient(endpoint)
        var reply = try await client.complete(system: system, messages: [ChatMessage(.user, user)], maxTokens: 1500)
        var (beats, errors) = parseBeats(reply, duration: footage.duration, speaker: speaker)
        if beats.isEmpty, !errors.isEmpty {
            // Ask afresh rather than echoing a garbled reply back (a broken reply
            // can be deeply nested and get the request itself rejected).
            reply = try await client.complete(system: system, messages: [
                ChatMessage(.user, user + "\n\nA previous attempt was invalid (\(errors.prefix(3).joined(separator: "; "))). Reply with valid JSON only."),
            ], maxTokens: 1500)
            (beats, errors) = parseBeats(reply, duration: footage.duration, speaker: speaker)
        }
        if ProcessInfo.processInfo.environment["CLIPFORGE_DEBUG"] != nil { print("model reply:\n\(reply)") }
        beats = beats.compactMap { snap($0, to: footage.words, duration: footage.duration) }
        // Spoken figures the model missed still get a stat card, and win over
        // a callout planned at nearly the same moment.
        for stat in heuristicBeats(footage, speaker: nil)
        where !beats.contains(where: { $0.kind == .stat && abs($0.start - stat.start) < 3 }) {
            beats.removeAll { $0.kind == .callout && abs($0.start - stat.start) < 3 }
            beats.append(stat)
        }
        // Lists the model missed become a checklist; the checklist replaces
        // callouts during the list.
        if !beats.contains(where: { $0.kind == .checklist }), let list = heuristicChecklist(footage.words) {
            beats.removeAll { $0.kind != .zoom && $0.start < list.end && $0.end > list.start }
            beats.append(list)
        }
        if !beats.contains(where: { $0.kind == .zoom }) { beats += heuristicZooms(footage.words, duration: footage.duration) }
        // A callout repeating a stat card's figure is redundant.
        let figures = beats.filter { $0.kind == .stat }.compactMap { $0.params["value"]?.number.map { String(format: "%g", $0) } }
        beats.removeAll { b in
            b.kind == .callout && figures.contains { b.params["text"]?.string?.contains($0) == true }
        }
        return (spaced(beats), true, errors.isEmpty ? nil : "Skipped \(errors.count) invalid graphic(s): \(errors.prefix(3).joined(separator: "; "))")
    }

    static func parseBeats(_ reply: String, duration: Double, speaker: String? = nil) -> ([Beat], [String]) {
        guard let json = extractJSONObject(reply), let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["beats"] as? [[String: Any]] else { return ([], ["no {\"beats\": […]} object"]) }
        var beats: [Beat] = [], errors: [String] = []
        for item in list {
            guard let kindName = item["kind"] as? String, let kind = Beat.Kind(rawValue: kindName) else {
                errors.append("unknown kind \(item["kind"] ?? "")"); continue
            }
            guard let start = (item["start"] as? NSNumber)?.doubleValue, start >= 0, start < duration - 0.5 else {
                errors.append("\(kindName) has a start outside the video"); continue
            }
            let length = min(5, max(2.5, (item["duration"] as? NSNumber)?.doubleValue ?? 3))
            var params: [String: JSONValue] = [:]
            switch kind {
            case .lowerThird:
                // Never a nameless lower third: use the given name or skip it.
                let given = (speaker ?? "").trimmingCharacters(in: .whitespaces)
                let name = given.isEmpty ? (item["name"] as? String ?? "") : given
                guard !name.isEmpty, !Self.placeholder(name) else { continue }
                let role = item["role"] as? String ?? ""
                params["name"] = .string(name)
                params["role"] = .string(Self.placeholder(role) ? "" : role)
            case .callout:
                let (text, inlineEmoji) = Self.splitEmoji(item["text"] as? String ?? "")
                guard !text.isEmpty, text.count <= 32 else {
                    errors.append("callout text missing or too long"); continue
                }
                // A bare figure belongs on a stat card, not a callout.
                if text.allSatisfy({ $0.isNumber || "%.,$×x ".contains($0) }) { continue }
                params["text"] = .string(text)
                let emoji = Self.singleEmoji(item["emoji"] as? String).nonEmpty ?? inlineEmoji
                if !emoji.isEmpty { params["emoji"] = .string(emoji) }
            case .checklist:
                let raw = item["items"] as? [Any] ?? []
                var items: [(text: String, at: Double)] = []
                for (i, it) in raw.enumerated() {
                    let text = (it as? [String: Any])?["text"] as? String ?? it as? String ?? ""
                    let at = ((it as? [String: Any])?["at"] as? NSNumber)?.doubleValue ?? start + Double(i) * 2
                    if !text.isEmpty { items.append((text, min(max(at, start), duration - 0.3))) }
                }
                guard items.count >= 2 else { errors.append("checklist needs 2 or more items"); continue }
                items.sort { $0.at < $1.at }
                params = Beat.checklistParams(title: item["title"] as? String ?? "", items: items)
                let end = min(duration, max(items.last!.at + 3, start + 4))
                beats.append(Beat(kind: kind, start: start, duration: end - start, params: params))
                continue
            case .keyword:
                let (text, inlineEmoji) = Self.splitEmoji(item["text"] as? String ?? "")
                guard !text.isEmpty, text.count <= 24 else {
                    errors.append("keyword text missing or too long"); continue
                }
                params["text"] = .string(text)
                params["emoji"] = .string(Self.singleEmoji(item["emoji"] as? String).nonEmpty ?? inlineEmoji)
            case .zoom:
                let scale = min(1.3, max(1.08, (item["scale"] as? NSNumber)?.doubleValue ?? 1.15))
                params["scale"] = .number(scale)
                let d = min(3.5, max(1, (item["duration"] as? NSNumber)?.doubleValue ?? 2))
                beats.append(Beat(kind: kind, start: start, duration: min(d, duration - start), params: params))
                continue
            case .stat:
                guard let value = (item["value"] as? NSNumber)?.doubleValue ?? (item["value"] as? String).flatMap(Double.init) else {
                    errors.append("stat without a number"); continue
                }
                params["value"] = .number(value)
                params["prefix"] = .string(item["prefix"] as? String ?? "")
                params["suffix"] = .string(item["suffix"] as? String ?? "")
                params["label"] = .string(item["label"] as? String ?? "")
            }
            beats.append(Beat(kind: kind, start: start, duration: min(length, duration - start), params: params))
        }
        return (beats, errors)
    }

    /// Models see sentence start times only, so move a graphic to the word it
    /// is about: a stat to its number, a callout or keyword to its first
    /// matching word within the next 8 seconds. Drops "100%" stats.
    static func snap(_ beat: Beat, to words: [TimedWord], duration: Double) -> Beat? {
        let bare = { (s: String) in s.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.symbols)) }
        let window = words.filter { $0.start >= beat.start - 1 && $0.start <= beat.start + 8 }
        var target: Double?
        switch beat.kind {
        case .stat:
            guard let v = beat.params["value"]?.number else { return beat }
            if v == 100 && beat.params["suffix"]?.string == "%" { return nil }
            let figure = String(format: "%g", v)
            target = window.first { $0.text.filter { $0.isNumber || $0 == "." }.trimmingCharacters(in: CharacterSet(charactersIn: ".")) == figure }?.start
        case .callout, .keyword:
            let stop: Set<String> = ["the", "a", "an", "to", "of", "your", "you", "is", "and", "for", "it", "in", "on"]
            let keys = (beat.params["text"]?.string ?? "").split(separator: " ").map { bare(String($0)) }
                .filter { $0.count > 2 && !stop.contains($0) }
            target = window.first { w in keys.contains { k in bare(w.text).hasPrefix(String(k.prefix(5))) } }?.start
        default:
            return beat
        }
        guard let t = target, abs(t - beat.start) > 0.2 else { return beat }
        var b = beat
        b.start = t
        b.duration = min(beat.duration, duration - t)
        return b
    }

    /// Text without emoji, and the first emoji it contained.
    static func splitEmoji(_ s: String) -> (String, String) {
        var first = ""
        let kept = s.filter { ch in
            let isEmoji = ch.unicodeScalars.contains { $0.properties.isEmojiPresentation || ($0.properties.isEmoji && $0.value > 0x2000) }
            if isEmoji && first.isEmpty { first = String(ch) }
            return !isEmoji
        }
        return (kept.split(separator: " ").joined(separator: " "), first)
    }

    /// One emoji or nothing (models sometimes send words or several).
    static func singleEmoji(_ s: String?) -> String {
        guard let s = s?.trimmingCharacters(in: .whitespaces), let first = s.first,
              first.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation || $0.properties.isEmoji && $0.value > 0x2000 })
        else { return "" }
        return String(first)
    }

    /// Drops graphics that would crowd each other (the skill's 2-second gap).
    /// Zooms change the footage, so they only need to stay apart from each other.
    static func spaced(_ beats: [Beat]) -> [Beat] {
        var kept: [Beat] = [], zooms: [Beat] = []
        for z in beats.filter({ $0.kind == .zoom }).sorted(by: { $0.start < $1.start }) {
            if let last = zooms.last, z.start < last.end + 3 { continue }
            zooms.append(z)
        }
        for b in beats.filter({ $0.kind != .zoom }).sorted(by: { $0.start < $1.start }) {
            if let last = kept.last(where: { $0.kind != .lowerThird || b.kind == .lowerThird }), b.start < last.end + 2 { continue }
            kept.append(b)
        }
        return (kept + zooms).sorted { $0.start < $1.start }
    }

    /// A checklist when the speaker enumerates ("First… Second… Finally…").
    static func heuristicChecklist(_ words: [TimedWord]) -> Beat? {
        let markers = ["first", "second", "third", "fourth", "next", "then", "finally", "lastly"]
        let stops: Set<String> = ["to", "for", "so", "because", "that", "which", "and", "but", "if", "when", "on", "in", "by"]
        var items: [(text: String, at: Double)] = []
        var i = 0
        while i < words.count {
            let w = words[i].text.lowercased().trimmingCharacters(in: .punctuationCharacters)
            let afterAnd = w == "and" && i + 1 < words.count
                && markers.contains(words[i + 1].text.lowercased().trimmingCharacters(in: .punctuationCharacters))
            if markers.contains(w) && (words[i].text.hasSuffix(",") || i + 1 < words.count) && !afterAnd {
                // Next 2–5 words, stopping at a joining word or the end of a phrase.
                var phrase: [TimedWord] = []
                var j = i + 1
                while j < words.count, phrase.count < 5 {
                    let bare = words[j].text.lowercased().trimmingCharacters(in: .punctuationCharacters)
                    if phrase.count >= 2 && stops.contains(bare) { break }
                    phrase.append(words[j])
                    if words[j].text.last.map({ ",.?!;:".contains($0) }) == true { break }
                    j += 1
                }
                if phrase.count >= 2 {
                    var text = phrase.map(\.text).joined(separator: " ").trimmingCharacters(in: .punctuationCharacters)
                    text = text.prefix(1).uppercased() + text.dropFirst()
                    items.append((text, words[i].start))
                }
                i = j
            } else { i += 1 }
        }
        // Items must be a real list: two or more, close together.
        guard items.count >= 2, items.last!.at - items.first!.at < 40 else { return nil }
        let start = max(0, items[0].at - 0.3)
        return Beat(kind: .checklist, start: start, duration: items.last!.at + 3 - start,
                    params: Beat.checklistParams(title: "", items: items))
    }

    /// Punch-ins on questions the speaker asks (a hook that works for most talks).
    static func heuristicZooms(_ words: [TimedWord], duration: Double) -> [Beat] {
        var out: [Beat] = []
        for s in sentences(words) where s.text.hasSuffix("?") {
            guard let last = words.last(where: { $0.start >= s.start && $0.text.hasSuffix("?") }) else { continue }
            let start = max(s.start, last.end - 1.6)
            if let prev = out.last, start < prev.end + 12 { continue }
            out.append(Beat(kind: .zoom, start: start, duration: min(2.2, duration - start), params: ["scale": .number(1.15)]))
        }
        return out
    }

    static func placeholder(_ s: String) -> Bool {
        ["unknown", "n/a", "none", "speaker", "your name", "name"].contains(s.lowercased().trimmingCharacters(in: .whitespaces))
    }

    static func heuristicBeats(_ footage: Footage, speaker: String?) -> [Beat] {
        var beats: [Beat] = []
        if let speaker, !speaker.trimmingCharacters(in: .whitespaces).isEmpty {
            beats.append(Beat(kind: .lowerThird, start: min(0.8, footage.duration / 4), duration: min(4, footage.duration / 2),
                              params: ["name": .string(speaker), "role": .string("")]))
        }
        let words = footage.words
        for (i, w) in words.enumerated() {
            let digits = w.text.filter { $0.isNumber || $0 == "." || $0 == "," }.replacingOccurrences(of: ",", with: "")
            guard let value = Double(digits.trimmingCharacters(in: CharacterSet(charactersIn: "."))), value > 1 else { continue }
            let next = i + 1 < words.count ? words[i + 1].text.lowercased() : ""
            let spelledSuffix = next.hasPrefix("percent") || next.hasPrefix("times")
            let suffix = w.text.contains("%") || next.hasPrefix("percent") ? "%" : (next.hasPrefix("times") || w.text.hasSuffix("x") ? "×" : "")
            // "100%" usually means "full", not a figure worth a card.
            if suffix == "%" && value == 100 { continue }
            // Label: the next few words, up to the end of the phrase.
            var labelWords: [String] = []
            for word in words[min(words.count, i + (spelledSuffix ? 2 : 1))..<min(words.count, i + 5)] {
                labelWords.append(word.text)
                if word.text.last.map({ ",.?!;:".contains($0) }) == true { break }
            }
            let label = labelWords.joined(separator: " ").trimmingCharacters(in: CharacterSet.punctuationCharacters)
            beats.append(Beat(kind: .stat, start: w.start, duration: min(3.5, footage.duration - w.start),
                              params: ["value": .number(value), "prefix": .string(w.text.hasPrefix("$") ? "$" : ""),
                                       "suffix": .string(suffix), "label": .string(label)]))
        }
        if let list = heuristicChecklist(footage.words) {
            beats.removeAll { $0.start < list.end && $0.end > list.start }
            beats.append(list)
        }
        beats += heuristicZooms(footage.words, duration: footage.duration)
        return spaced(beats)
    }

    /// Words grouped into sentences, with the time each starts.
    static func sentences(_ words: [TimedWord]) -> [(start: Double, text: String)] {
        var out: [(Double, String)] = [], current: [TimedWord] = []
        for w in words {
            current.append(w)
            if w.text.last.map({ ".?!".contains($0) }) == true || current.count >= 25 {
                out.append((current[0].start, current.map(\.text).joined(separator: " "))); current = []
            }
        }
        if !current.isEmpty { out.append((current[0].start, current.map(\.text).joined(separator: " "))) }
        return out
    }
}

// MARK: - Export

/// Renders the overlay layer once (HEVC with alpha, cached by content) and
/// composites it over the footage with the presenter's audio.
@MainActor
public final class TalkingHeadExporter {
    private let package: ProjectPackage
    private let catalog: TemplateCatalog

    public init(package: ProjectPackage, catalog: TemplateCatalog) {
        self.package = package; self.catalog = catalog
    }

    @discardableResult
    public func export(_ project: Project, to output: URL? = nil,
                       progress: @escaping @MainActor (ExportPipeline.Progress) -> Void = { _ in }) async throws -> URL {
        guard let footage = project.footage else { throw CocoaError(.fileNoSuchFile) }
        try package.ensureFolders()
        let format = project.format
        let footageURL = package.media.appendingPathComponent(footage.file)

        // 1. Overlay layer.
        let params = TalkingHead.overlayParams(project)
        let enc = JSONEncoder(); enc.outputFormatting = .sortedKeys
        var hasher = SHA256()
        hasher.update(data: catalog.sourceData("th-overlay"))
        hasher.update(data: try enc.encode(params))
        hasher.update(data: Data("\(format.width)x\(format.height)@\(format.fps)".utf8))
        let key = hasher.finalize().prefix(12).map { String(format: "%02x", $0) }.joined()
        let overlayURL = package.sceneCache.appendingPathComponent("overlay-\(key).mov")
        if !FileManager.default.fileExists(atPath: overlayURL.path) {
            let renderer = TemplateRenderer(format: format)
            _ = try await renderer.load(template: catalog.entry("th-overlay"), root: catalog.root,
                                        params: params.mapValues(\.foundation), transparent: true)
            let frames = Int((footage.duration * Double(format.fps)).rounded(.up))
            let partial = overlayURL.appendingPathExtension("partial")
            let writer = try MovieWriter(url: partial, format: format, codec: .hevcWithAlpha)
            for i in 0..<frames {
                try Task.checkCancellation()
                try await writer.append(try await renderer.frame(at: Double(i) / Double(format.fps)))
                if i % 30 == 0 {
                    progress(.init(fraction: Double(i) / Double(frames) * 0.7, message: "Drawing captions and graphics"))
                }
            }
            try await writer.finish()
            try FileManager.default.moveItem(at: partial, to: overlayURL)
        }

        // 2. Composite over the footage.
        progress(.init(fraction: 0.72, message: "Compositing"))
        let base = AVURLAsset(url: footageURL), overlay = AVURLAsset(url: overlayURL)
        let duration = try await base.load(.duration)
        let composition = AVMutableComposition()
        guard let baseSource = try await base.loadTracks(withMediaType: .video).first,
              let overlaySource = try await overlay.loadTracks(withMediaType: .video).first,
              let baseTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: OverlayCompositor.baseTrackID),
              let overlayTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: OverlayCompositor.overlayTrackID)
        else { throw CocoaError(.fileReadCorruptFile) }
        try baseTrack.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: baseSource, at: .zero)
        let overlayDuration = try await overlay.load(.duration)
        try overlayTrack.insertTimeRange(CMTimeRange(start: .zero, duration: min(overlayDuration, duration)),
                                         of: overlaySource, at: .zero)
        if let audio = try await base.loadTracks(withMediaType: .audio).first,
           let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try audioTrack.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: audio, at: .zero)
        }

        _ = overlayTrack
        let instruction = OverlayInstruction(timeRange: CMTimeRange(start: .zero, duration: duration),
                                             baseTransform: try await baseSource.load(.preferredTransform),
                                             framing: project.framing, zooms: ZoomCurve(project.beats))
        let videoComposition = AVMutableVideoComposition()
        videoComposition.customVideoCompositorClass = OverlayCompositor.self
        videoComposition.renderSize = CGSize(width: format.width, height: format.height)
        videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(format.fps))
        videoComposition.instructions = [instruction]

        let safeTitle = project.title.replacingOccurrences(of: "[^A-Za-z0-9 _-]", with: "", options: .regularExpression)
        let out = output ?? package.exports.appendingPathComponent(
            "\(safeTitle.isEmpty ? "export" : safeTitle) \(project.aspect.shortLabel.replacingOccurrences(of: ":", with: "x")).mp4")
        try? FileManager.default.removeItem(at: out)
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw CocoaError(.featureUnsupported)
        }
        session.videoComposition = videoComposition
        progress(.init(fraction: 0.75, message: "Encoding MP4"))
        try await session.export(to: out, as: .mp4)
        progress(.init(fraction: 1, message: "Exported"))
        return out
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
