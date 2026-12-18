import Foundation

/// Places sound effects through a video: on cuts, into and onto chapter
/// starts, at the very start and under the ending, so a video stops feeling
/// like a slideshow. All effects are made in code (AudioMixer), so this costs
/// nothing and is the same every time.
public enum SoundDesign: String, Codable, CaseIterable, Sendable {
    /// Quiet: the look's own cut sound, a soft swell into each chapter.
    case subtle
    /// Film trailer: whooshes on cuts, risers into chapter hits, a boom at the start.
    case cinematic
    /// Shorts and Reels: shutter clicks and snaps on cuts, glitch accents, hard hits.
    case punchy

    public var label: String {
        switch self {
        case .subtle: "Subtle"
        case .cinematic: "Cinematic"
        case .punchy: "Punchy"
        }
    }
    public var detail: String {
        switch self {
        case .subtle: "Soft sounds on cuts, a swell into each chapter"
        case .cinematic: "Whooshes, risers into hits, a boom at the start"
        case .punchy: "Clicks and snaps on every cut, glitch accents"
        }
    }
}

/// A steady beat (from the music bed's tempo), for lining things up with the music.
public struct BeatGrid: Sendable, Hashable {
    public let bpm: Double
    public let offset: Double
    public init(bpm: Double, offset: Double = 0) { self.bpm = bpm; self.offset = offset }
    public var beat: Double { 60 / bpm }
    /// The nearest beat (or half beat with `half`) to `t`.
    public func nearest(_ t: Double, half: Bool = false) -> Double {
        let step = half ? beat / 2 : beat
        return offset + ((t - offset) / step).rounded() * step
    }
    /// Whether `t` is within `tolerance` seconds of a beat.
    public func onBeat(_ t: Double, tolerance: Double = 0.05, half: Bool = true) -> Bool {
        abs(nearest(t, half: half) - t) <= tolerance
    }
}

public enum SoundDesigner {
    /// Cues for a video whose shots change at `cuts` (seconds, not counting 0),
    /// with chapters starting at `chapters`, lasting `duration`.
    public static func cues(_ design: SoundDesign, cuts: [Double], chapters: [Double], duration: Double,
                            lookCut: String? = nil) -> [AudioMixer.Cue] {
        var out: [AudioMixer.Cue] = []
        let chapterSet = Set(chapters.map { ($0 * 10).rounded() })
        func isChapter(_ t: Double) -> Bool { chapterSet.contains((t * 10).rounded()) }
        // Alternate the side so cuts move across the stereo field.
        var side = 1.0
        switch design {
        case .subtle:
            for t in cuts where !isChapter(t) { out.append(.init(time: t, sound: lookCut ?? "whoosh", gain: -20)) }
            for t in chapters {
                out.append(.init(time: t, sound: "swell", gain: -20, align: "end"))
                out.append(.init(time: t, sound: "thump", gain: -16))
            }
            if duration > 6 { out.append(.init(time: max(0, duration - 2.2), sound: "shimmer", gain: -24)) }
        case .cinematic:
            out.append(.init(time: 0.02, sound: "boom", gain: -12))
            for t in cuts where !isChapter(t) {
                out.append(.init(time: max(0, t - 0.2), sound: "whoosh", gain: -19, pan: 0.35 * side)); side = -side
            }
            for t in chapters {
                out.append(.init(time: t, sound: "riser", gain: -18, align: "end"))
                out.append(.init(time: t, sound: "impact", gain: -11))
                out.append(.init(time: t, sound: "subdrop", gain: -15))
            }
            if duration > 6 { out.append(.init(time: max(0, duration - 2.4), sound: "shimmer", gain: -20)) }
        case .punchy:
            out.append(.init(time: 0.02, sound: "impact", gain: -11))
            for (n, t) in cuts.enumerated() where !isChapter(t) {
                let sound = n % 4 == 3 ? "glitch" : n % 2 == 0 ? "shutter" : "snap"
                out.append(.init(time: t, sound: sound, gain: sound == "glitch" ? -19 : -17, pan: 0.25 * side)); side = -side
            }
            for t in chapters {
                out.append(.init(time: t, sound: "riser", gain: -19, align: "end"))
                out.append(.init(time: t, sound: "impact", gain: -10))
                out.append(.init(time: t + 0.02, sound: "flash", gain: -16))
            }
        }
        return out.filter { $0.time >= 0 && $0.time < duration + 0.5 }.sorted { $0.time < $1.time }
    }
}
