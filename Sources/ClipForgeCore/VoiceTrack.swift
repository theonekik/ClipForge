import AVFoundation
import CryptoKit
import Foundation

/// One continuous narration for a whole script, with the time of every word
/// as the script spells it. Faceless videos cut on these words: the voice is
/// the clock (after the roblox-reels and cartoon-short skills).
public struct VoiceTrack: Codable, Hashable, Sendable {
    /// A script word with its time in the track.
    public struct Word: Codable, Hashable, Sendable {
        public var text: String          // as written in the script, punctuation kept
        public var start: Double
        public var end: Double
        public var paragraph: Int
        /// False when the transcript didn't contain it and its time was shared out.
        public var heard: Bool
    }

    public var file: String              // in the package's media folder
    /// The per-paragraph clips it was joined from (kept as a cache, so editing
    /// one paragraph re-narrates only that one).
    public var paragraphFiles: [String] = []
    public var duration: Double
    public var script: String
    public var voice: VoiceChoice
    public var words: [Word]
    /// Where each paragraph starts in the track.
    public var paragraphStarts: [Double]
    /// Engines that spoke instead of the chosen voice, and why.
    public var fallbacks: [String]

    public var heardFraction: Double {
        words.isEmpty ? 0 : Double(words.filter(\.heard).count) / Double(words.count)
    }

    public func isCurrent(script: String, voice: VoiceChoice) -> Bool { self.script == script && self.voice == voice }
}

public struct VoiceTrackBuilder: Sendable {
    public let settings: AppSettings
    /// Silence between paragraphs, in seconds.
    public var paragraphGap = 0.45

    public init(settings: AppSettings) { self.settings = settings }

    /// Narrates `script` one paragraph at a time (each cached by text and
    /// voice), joins the clips into one track, transcribes it on this Mac and
    /// aligns the transcript to the script's own words.
    public func build(script: String, voice: VoiceChoice, into package: ProjectPackage,
                      status: @Sendable (String) async -> Void = { _ in }) async throws -> VoiceTrack {
        let paragraphs = Self.paragraphs(script)
        guard !paragraphs.isEmpty else { throw NarrationError.failed("the script is empty") }
        let narrator = Narrator(settings: settings)
        var clips: [(url: URL, duration: Double)] = []
        var fallbacks: [String] = []
        for (i, p) in paragraphs.enumerated() {
            await status("Narrating paragraph \(i + 1) of \(paragraphs.count)")
            // One voice throughout: retry the chosen voice rather than switch mid-video.
            let n = try await narrator.narrate(p, voice: voice, into: package, fallback: false, retryDelays: [3, 10, 30])
            if let reason = n.fallbackReason { fallbacks.append("paragraph \(i + 1) needed a retry: \(reason.prefix(160))") }
            clips.append((package.media.appendingPathComponent(n.file), n.duration))
        }

        await status("Joining the narration")
        let digest = SHA256.hash(data: Data((voice.label + "\n" + script).utf8)).prefix(8)
            .map { String(format: "%02x", $0) }.joined()
        let out = package.media.appendingPathComponent("track-\(digest).m4a")
        var starts: [Double] = []
        let duration = try await Self.join(clips.map(\.url), gap: paragraphGap, to: out, starts: &starts)

        await status("Timing every word")
        let heard = try await Transcriber.transcribe(out)
        let words = Self.align(paragraphs: paragraphs, starts: starts, durations: clips.map(\.duration), heard: heard)
        return VoiceTrack(file: out.lastPathComponent, paragraphFiles: clips.map(\.url.lastPathComponent),
                          duration: duration, script: script, voice: voice,
                          words: words, paragraphStarts: starts, fallbacks: fallbacks)
    }

    /// Paragraphs, with long ones split at sentence ends so no request runs
    /// past ~900 characters (TTS services cut or slur very long input).
    public static func paragraphs(_ script: String, maxChars: Int = 900) -> [String] {
        let raw = script.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        var paragraphs: [String] = [], current = ""
        for line in raw {
            if line.isEmpty { if !current.isEmpty { paragraphs.append(current); current = "" }; continue }
            current = current.isEmpty ? line : current + " " + line
        }
        if !current.isEmpty { paragraphs.append(current) }
        return paragraphs.flatMap { p -> [String] in
            guard p.count > maxChars else { return [p] }
            var parts: [String] = [], part = ""
            p.enumerateSubstrings(in: p.startIndex..., options: .bySentences) { s, _, _, _ in
                guard let s = s?.trimmingCharacters(in: .whitespaces) else { return }
                if !part.isEmpty, part.count + s.count + 1 > maxChars { parts.append(part); part = "" }
                part = part.isEmpty ? s : part + " " + s
            }
            if !part.isEmpty { parts.append(part) }
            return parts
        }
    }

    /// Joins audio files with silence between them into one AAC file.
    static func join(_ files: [URL], gap: Double, to out: URL, starts: inout [Double]) async throws -> Double {
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw NarrationError.failed("couldn't make an audio track")
        }
        var cursor = CMTime.zero
        let gapTime = CMTime(seconds: gap, preferredTimescale: 48_000)
        for (i, file) in files.enumerated() {
            let asset = AVURLAsset(url: file)
            guard let source = try await asset.loadTracks(withMediaType: .audio).first else { continue }
            let length = try await asset.load(.duration)
            if i > 0 { cursor = cursor + gapTime }
            starts.append(cursor.seconds)
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: source, at: cursor)
            cursor = cursor + length
        }
        try? FileManager.default.removeItem(at: out)
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
            throw NarrationError.failed("couldn't export the narration")
        }
        try await session.export(to: out, as: .m4a)
        return cursor.seconds
    }

    // MARK: Alignment

    static func normalize(_ s: String) -> String {
        s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    /// Gives every script word a time: words the transcript contains take its
    /// times (matched in order, tolerant of small spelling differences); the
    /// rest share out the time between their matched neighbours by length.
    static func align(paragraphs: [String], starts: [Double], durations: [Double], heard: [TimedWord]) -> [VoiceTrack.Word] {
        var script: [(text: String, key: String, paragraph: Int)] = []
        for (pi, p) in paragraphs.enumerated() {
            for w in p.split(whereSeparator: \.isWhitespace) {
                let key = normalize(String(w))
                if !key.isEmpty { script.append((String(w), key, pi)) }
            }
        }
        // The transcriber may join or split tokens ("1967", "can't"); compare on normalized keys.
        let spoken = heard.map { (key: normalize($0.text), word: $0) }.filter { !$0.key.isEmpty }
        let n = script.count, m = spoken.count
        // Needleman–Wunsch on keys: match 2, near-match 1, gap -1.
        func score(_ a: String, _ b: String) -> Int {
            if a == b { return 2 }
            if a.count > 3, b.count > 3, (a.hasPrefix(b) || b.hasPrefix(a) || levenshtein(a, b) <= 1) { return 1 }
            return -2
        }
        var dp = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in 0...n { dp[i][0] = -i }
        for j in 0...m { dp[0][j] = -j }
        if n > 0 && m > 0 {
            for i in 1...n {
                for j in 1...m {
                    dp[i][j] = max(dp[i - 1][j - 1] + score(script[i - 1].key, spoken[j - 1].key),
                                   dp[i - 1][j] - 1, dp[i][j - 1] - 1)
                }
            }
        }
        var match = [Int?](repeating: nil, count: n)
        var i = n, j = m
        while i > 0 && j > 0 {
            let s = score(script[i - 1].key, spoken[j - 1].key)
            if dp[i][j] == dp[i - 1][j - 1] + s {
                if s > 0 { match[i - 1] = j - 1 }
                i -= 1; j -= 1
            } else if dp[i][j] == dp[i - 1][j] - 1 { i -= 1 } else { j -= 1 }
        }

        var words = script.map { VoiceTrack.Word(text: $0.text, start: 0, end: 0, paragraph: $0.paragraph, heard: false) }
        for (k, mj) in match.enumerated() {
            guard let mj else { continue }
            words[k].start = spoken[mj].word.start; words[k].end = spoken[mj].word.end; words[k].heard = true
        }
        // Fill runs of unheard words between anchors (paragraph edges count as anchors).
        var k = 0
        while k < words.count {
            guard !words[k].heard else { k += 1; continue }
            var e = k
            while e < words.count, !words[e].heard { e += 1 }
            let p = words[k].paragraph
            let left = k > 0 && words[k - 1].paragraph == p ? words[k - 1].end
                : (p < starts.count ? starts[p] : (k > 0 ? words[k - 1].end : 0))
            let pEnd = p < starts.count ? starts[p] + durations[p] : left + 1
            let right = e < words.count && words[e].paragraph == p ? words[e].start : pEnd
            let span = Array(k..<e)
            let weights = span.map { Double(max(1, script[$0].key.count)) }, total = weights.reduce(0, +)
            var t = left
            for (idx, w) in zip(span, weights) {
                let d = max(0, right - left) * w / total
                words[idx].start = t; words[idx].end = t + d; t += d
            }
            k = e
        }
        return words
    }

    static func levenshtein(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var prev = Array(0...b.count)
        for i in 1...max(1, a.count) where !a.isEmpty {
            var cur = [i] + Array(repeating: 0, count: b.count)
            for j in 1...max(1, b.count) where !b.isEmpty {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return a.isEmpty ? b.count : prev[b.count]
    }
}
