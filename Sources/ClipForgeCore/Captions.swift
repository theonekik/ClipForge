import Foundation

/// Word-synced caption cues for faceless videos, after the captions skill
/// (roblox-reels / claude-shorts): a cue never crosses a sentence, comma or
/// pause, never ends on a glue word, avoids a lone word where it can, and
/// appears on the frame its first word is spoken.
public enum FacelessCaptions {
    public struct Cue: Codable, Hashable, Sendable {
        public struct Word: Codable, Hashable, Sendable { public var w: String; public var s: Double; public var e: Double; public var key: Bool }
        public var s: Double
        public var e: Double
        public var words: [Word]
        public var text: String { words.map(\.w).joined(separator: " ") }
    }

    public typealias Style = CaptionSettings.Style

    static let glue: Set<String> = ["the", "a", "an", "of", "to", "in", "on", "at", "for", "with", "and", "or", "but",
                                    "by", "from", "as", "is", "was", "are", "were", "be", "your", "my", "his", "her",
                                    "their", "our", "its", "that", "this", "these", "those", "than", "into", "about"]

    /// Cues of at most `maxWords` words and `maxChars` characters.
    public static func cues(_ words: [VoiceTrack.Word], maxWords: Int, maxChars: Int, keywords: Set<String> = [],
                            uppercase: Bool) -> [Cue] {
        var cues: [[VoiceTrack.Word]] = [], cur: [VoiceTrack.Word] = []
        func flush() { if !cur.isEmpty { cues.append(cur); cur = [] } }
        for (i, w) in words.enumerated() {
            let len = cur.map(\.text.count).reduce(0, +) + cur.count + w.text.count
            if !cur.isEmpty && (cur.count >= maxWords || len > maxChars) {
                // Don't end on a glue word: carry it into the next cue.
                if cur.count > 1, let last = cur.last, glue.contains(VoiceTrackBuilder.normalize(last.text)) {
                    let carried = cur.removeLast(); flush(); cur = [carried]
                } else { flush() }
            }
            cur.append(w)
            let next = i + 1 < words.count ? words[i + 1] : nil
            let punct = w.text.last.map { ".?!,;:—".contains($0) } ?? false
            let pause = next.map { $0.start - w.end > 0.3 } ?? true
            let paragraph = next.map { $0.paragraph != w.paragraph } ?? true
            if punct || pause || paragraph { flush() }
        }
        flush()
        // A lone word joins its neighbour when they were spoken without a break.
        var merged: [[VoiceTrack.Word]] = []
        for c in cues {
            if let prev = merged.last, maxWords > 1, (c.count == 1 || prev.count == 1),
               prev.count + c.count <= maxWords + 1,
               !(prev.last!.text.last.map { ".?!".contains($0) } ?? false),
               c[0].start - prev.last!.end < 0.2, c[0].paragraph == prev.last!.paragraph,
               (prev + c).map(\.text.count).reduce(0, +) + prev.count + c.count - 1 <= maxChars {
                merged[merged.count - 1] = prev + c
            } else { merged.append(c) }
        }
        var out = merged.map { ws in
            Cue(s: ws[0].start, e: ws.last!.end, words: ws.map {
                let clean = $0.text
                return Cue.Word(w: uppercase ? clean.uppercased() : clean, s: $0.start, e: $0.end,
                                key: keywords.contains(VoiceTrackBuilder.normalize(clean)))
            })
        }
        // Hold until the next cue, but leave 0.25 s after the last word when the voice pauses.
        for i in out.indices {
            let next = i + 1 < out.count ? out[i + 1].s : out[i].e + 0.6
            out[i].e = next - out[i].e > 0.5 ? out[i].e + 0.25 : next
        }
        return out
    }

    /// Where captions sit and how big, per shape (fractions of frame height).
    public static func placement(_ aspect: AspectPreset, style: Style) -> (size: Double, y: Double) {
        switch (aspect, style) {
        case (.landscape16x9, .clean): (0.042, 0.885)
        case (.landscape16x9, _): (0.058, 0.82)
        case (_, .clean): (0.026, 0.70)
        default: (0.036, 0.715)
        }
    }

    /// Platform UI zones a caption must stay out of, as fractions of the frame
    /// (Shorts/Reels/TikTok: right 16 %, bottom 25 %, top 8 %).
    public static func blockedZones(_ aspect: AspectPreset) -> [(x0: Double, y0: Double, x1: Double, y1: Double)] {
        switch aspect {
        case .portrait9x16, .portrait4x5: [(0.84, 0, 1, 1), (0, 0.75, 1, 1), (0, 0, 1, 0.08)]
        default: [(0, 0, 1, 0.03), (0, 0.97, 1, 1), (0, 0, 0.03, 1), (0.97, 0, 1, 1)]
        }
    }
}
