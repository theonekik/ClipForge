import AVFoundation
import Foundation

/// Turns moments of a long faceless video into 9:16 Shorts. A moment is a run
/// of whole paragraphs, 25–58 s long, that stands on its own. The Short reuses
/// the long video's recorded voice (cut, not re-spoken), so it costs nothing
/// to voice and sounds the same; its shots are cut again at a Short's pace.
public struct ShortsMaker: Sendable {
    public struct Moment: Hashable, Sendable, Identifiable {
        public var id: Int { first }
        /// Paragraphs `first...last` of the voice track.
        public var first: Int
        public var last: Int
        public var start: Double
        public var end: Double
        public var text: String
        public var title: String
        public var score: Double
        public var duration: Double { end - start }
    }

    public var minSeconds = 25.0
    public var maxSeconds = 58.0
    public init() {}

    /// The best moments, best first, not overlapping.
    public func moments(in plan: FacelessPlan, count: Int = 3) -> [Moment] {
        guard let track = plan.voiceTrack else { return [] }
        let paras = VoiceTrackBuilder.paragraphs(plan.script)
        let starts = track.paragraphStarts
        guard paras.count == starts.count, !paras.isEmpty else { return [] }
        func end(_ p: Int) -> Double {
            let words = track.words.filter { $0.paragraph == p }
            return (words.last?.end ?? (p + 1 < starts.count ? starts[p + 1] : track.duration)) + 0.35
        }
        let chapterOf = plan.chapterOfParagraph
        var all: [Moment] = []
        for a in paras.indices {
            for b in a..<paras.count {
                let s = max(0, starts[a] - 0.05), e = min(track.duration, end(b))
                if e - s > maxSeconds { break }
                if e - s < minSeconds { continue }
                let text = paras[a...b].joined(separator: "\n\n")
                all.append(Moment(first: a, last: b, start: s, end: e, text: text,
                                  title: a < chapterOf.count && chapterOf[a] < plan.chapters.count ? plan.chapters[chapterOf[a]].title : "",
                                  score: score(paras[a], text: text, duration: e - s,
                                               chapterStart: a == 0 || (a < chapterOf.count && chapterOf[a] != chapterOf[a - 1]))))
            }
        }
        var picked: [Moment] = []
        for m in all.sorted(by: { $0.score > $1.score }) where picked.count < count {
            if picked.allSatisfy({ m.last < $0.first || m.first > $0.last }) { picked.append(m) }
        }
        return picked
    }

    /// A moment scores for a hook in its first line, numbers, "you", a clean
    /// start, and a length near 40 s.
    func score(_ opening: String, text: String, duration: Double, chapterStart: Bool) -> Double {
        let first = opening.split(whereSeparator: { ".?!".contains($0) }).first.map(String.init) ?? opening
        let lower = text.lowercased(), firstLower = first.lowercased()
        var s = 0.0
        if opening.contains("?") { s += 2 }
        if first.rangeOfCharacter(from: .decimalDigits) != nil
            || ["one", "two", "three", "hundred", "thousand", "million", "billion", "percent"].contains(where: { firstLower.contains($0) }) { s += 1.5 }
        if firstLower.contains("you") { s += 1 }
        if ["but", "and", "so", "this", "that", "it", "they", "he", "she", "which"].contains(firstLower.split(separator: " ").first.map(String.init) ?? "") { s -= 2 }
        if chapterStart { s += 1.5 }
        for w in ["secret", "nobody", "never", "why", "how", "strange", "surprising", "actually", "mistake", "wrong", "truth"] where lower.contains(w) { s += 0.4 }
        s -= abs(duration - 40) / 12
        return s
    }

    /// Writes a new 9:16 project for `moment` next to the long one and returns it.
    public func makeShort(from project: Project, package: ProjectPackage, moment: Moment, look: Look,
                          into url: URL) throws -> (ProjectPackage, Project) {
        guard let plan = project.faceless, let track = plan.voiceTrack else { throw CocoaError(.featureUnsupported) }
        let pkg = try ProjectPackage.create(at: url, project: Project(title: "", kind: .faceless))
        // Cut the voice.
        let src = try AVAudioFile(forReading: package.media.appendingPathComponent(track.file))
        let rate = src.processingFormat.sampleRate
        let a = AVAudioFramePosition(moment.start * rate), n = AVAudioFrameCount((moment.end - moment.start) * rate)
        src.framePosition = a
        guard let buf = AVAudioPCMBuffer(pcmFormat: src.processingFormat, frameCapacity: n) else { throw CocoaError(.fileReadUnknown) }
        try src.read(into: buf, frameCount: n)
        // Soft edges so the cut doesn't click.
        if let ch = buf.floatChannelData {
            let fade = min(Int(buf.frameLength) / 4, Int(rate * 0.03))
            for c in 0..<Int(buf.format.channelCount) {
                for i in 0..<fade {
                    let k = Float(i) / Float(max(1, fade))
                    ch[c][i] *= k; ch[c][Int(buf.frameLength) - 1 - i] *= k
                }
            }
        }
        let file = "short-voice-\(UUID().uuidString.prefix(8)).wav"
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
                                       AVNumberOfChannelsKey: buf.format.channelCount, AVLinearPCMBitDepthKey: 32,
                                       AVLinearPCMIsFloatKey: true]
        let out = try AVAudioFile(forWriting: pkg.media.appendingPathComponent(file), settings: settings,
                                  commonFormat: .pcmFormatFloat32, interleaved: false)
        try out.write(from: buf)

        let paras = VoiceTrackBuilder.paragraphs(plan.script)
        let script = paras[moment.first...moment.last].joined(separator: "\n\n")
        var short = Project(title: Self.title(for: moment, long: project.title), kind: .faceless)
        short.voice = project.voice
        short.captions = project.captions
        short.captions.style = .pop
        short.formats = [.portrait9x16]
        short.aspect = .portrait9x16
        short.style = project.style
        short.motion = project.motion
        var p = FacelessPlan(look: plan.look, chapters: [Chapter(title: moment.title.isEmpty ? "Main" : moment.title, text: script)])
        p.sound = plan.sound
        let words = track.words.filter { $0.paragraph >= moment.first && $0.paragraph <= moment.last }.map { w -> VoiceTrack.Word in
            var w = w
            w.start = max(0, w.start - moment.start); w.end = max(w.start, w.end - moment.start)
            w.paragraph -= moment.first
            return w
        }
        p.voiceTrack = VoiceTrack(file: file, paragraphFiles: [], duration: moment.end - moment.start, script: p.script,
                                  voice: track.voice, words: words,
                                  paragraphStarts: track.paragraphStarts[moment.first...moment.last].map { max(0, $0 - moment.start) },
                                  fallbacks: [])
        let range = look.shotRange(for: .portrait9x16)
        p.shots = ShotPlanner.plan(p.voiceTrack!, minSeconds: range.min, maxSeconds: range.max)
        ShotFiller.fill(&p, look: look)
        p.tail = 0.6
        short.faceless = p
        try pkg.save(short)
        return (pkg, short)
    }

    public static func title(for m: Moment, long: String) -> String {
        let first = m.text.split(whereSeparator: { ".?!".contains($0) }).first.map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        let t = first.count <= 60 ? first : String(first.prefix(57)) + "…"
        return t.isEmpty ? "\(long) (Short)" : t
    }
}
