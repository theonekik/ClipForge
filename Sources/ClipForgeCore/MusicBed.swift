import AVFoundation
import Foundation

/// A music bed made on the Mac, so every video can have music without a
/// licence question: soft pads, a plucked arpeggio, bass and light drums
/// over a four-chord loop. Deterministic for a mood and length. A project's
/// sound.music of "bed:<mood>" asks for one.
public enum MusicBed {
    public enum Mood: String, CaseIterable, Sendable {
        case warm, curious, upbeat, tense, calm
        public var label: String {
            switch self {
            case .warm: "Warm story"
            case .curious: "Curious"
            case .upbeat: "Upbeat"
            case .tense: "Tense"
            case .calm: "Calm"
            }
        }
        var bpm: Double { [.warm: 92, .curious: 100, .upbeat: 118, .tense: 84, .calm: 72][self]! }
        /// Chords as semitones from A2 (110 Hz); four bars, one chord a bar.
        var chords: [[Int]] {
            switch self {
            case .warm: [[3, 7, 10], [10, 14, 17], [12, 15, 19], [8, 12, 15]]          // C G Am F
            case .curious: [[0, 3, 7], [8, 12, 15], [3, 7, 10], [10, 14, 17]]          // Am F C G
            case .upbeat: [[5, 9, 12], [0, 4, 7], [2, 5, 9], [10, 14, 17]]            // D A Bm G
            case .tense: [[0, 3, 7], [1, 5, 8], [0, 3, 7], [-2, 2, 5]]                 // Am Bb Am G
            case .calm: [[3, 7, 10, 14], [8, 12, 15, 19], [5, 8, 12, 15], [10, 14, 17, 20]]
            }
        }
        var drums: Bool { self != .calm }
    }

    public static func mood(of music: String?) -> Mood? {
        guard let music, music.hasPrefix("bed:") else { return nil }
        return Mood(rawValue: String(music.dropFirst(4))) ?? .warm
    }

    /// Writes a bed of at least `duration` seconds to `url` (48 kHz stereo).
    public static func render(_ mood: Mood, duration: Double, to url: URL) throws {
        let rate = 48_000.0
        let frames = Int((duration + 1) * rate)
        let beat = 60 / mood.bpm, bar = beat * 4
        var left = [Float](repeating: 0, count: frames), right = [Float](repeating: 0, count: frames)
        func hz(_ semis: Int) -> Double { 110 * pow(2, Double(semis) / 12) }
        func add(_ start: Double, _ length: Double, pan: Float, _ voice: (Double) -> Double) {
            let a = max(0, Int(start * rate)), b = min(frames, Int((start + length) * rate))
            guard a < b else { return }
            let l = (1 - pan) * 0.5 + 0.5 * (1 - abs(pan)), r = (1 + pan) * 0.5 + 0.5 * (1 - abs(pan))
            for i in a..<b {
                let v = Float(voice(Double(i) / rate - start))
                left[i] += v * l; right[i] += v * r
            }
        }
        var rng = SplitMix(seed: UInt64(Mood.allCases.firstIndex(of: mood) ?? 0) &+ 7)
        let bars = Int(ceil(duration / bar)) + 1
        for n in 0..<bars {
            let t0 = Double(n) * bar
            let chord = mood.chords[n % 4]
            let section = n < 2 ? 0 : (n / 8) % 2 == 0 ? 1 : 2   // intro, A, B (B is busier)
            // Pad: three soft detuned voices with a slow swell, an octave up.
            for (k, s) in chord.enumerated() {
                let f = hz(s + 12)
                add(t0, bar + 0.6, pan: Float(k - 1) * 0.5) { t in
                    let env = min(1, t / 0.5) * max(0, min(1, (bar + 0.6 - t) / 0.6))
                    let w = sin(2 * .pi * f * t) + 0.35 * sin(2 * .pi * f * 2.003 * t) + 0.15 * sin(2 * .pi * f * 3.01 * t)
                    return 0.045 * env * w
                }
            }
            // Bass: root on the beat, an octave down.
            let root = hz(chord[0] - 12)
            for b in 0..<4 where section > 0 || b == 0 {
                add(t0 + Double(b) * beat, beat * 0.9, pan: 0) { t in
                    let env = min(1, t / 0.01) * exp(-t * 2.2)
                    return 0.16 * env * (sin(2 * .pi * root * t) + 0.25 * sin(4 * .pi * root * t))
                }
            }
            // Arpeggio: eighth notes over the chord, two octaves up.
            if section > 0 || n == 1 {
                let notes = chord + [chord[0] + 12]
                let pattern = [0, 1, 2, 3, 2, 1, 2, 3]
                for e in 0..<8 {
                    if section == 1 && e % 2 == 1 && rng.next() % 3 == 0 { continue }
                    let f = hz(notes[pattern[e] % notes.count] + 24)
                    add(t0 + Double(e) * beat / 2, beat * 1.5, pan: e % 2 == 0 ? -0.35 : 0.35) { t in
                        let env = min(1, t / 0.004) * exp(-t * 5.5)
                        return 0.05 * env * (sin(2 * .pi * f * t) + 0.3 * sin(4 * .pi * f * t) * exp(-t * 9))
                    }
                }
            }
            // Drums: soft kick, clap on 2 and 4, closed hats.
            guard mood.drums, section > 0 else { continue }
            for b in 0..<4 {
                let tb = t0 + Double(b) * beat
                if b % 2 == 0 || (section == 2 && b == 3) {
                    add(tb, 0.35, pan: 0) { t in
                        let f = 50 + 90 * exp(-t * 30)
                        return 0.32 * exp(-t * 9) * sin(2 * .pi * f * t)
                    }
                }
                if b % 2 == 1 {
                    var r = SplitMix(seed: UInt64(n * 4 + b))
                    add(tb, 0.2, pan: 0.1) { t in 0.07 * exp(-t * 22) * (Double(r.next() % 2000) / 1000 - 1) }
                }
                for h in 0..<2 where section == 2 || h == 1 {
                    var r = SplitMix(seed: UInt64(n * 8 + b * 2 + h) &+ 99)
                    add(tb + Double(h) * beat / 2, 0.06, pan: 0.3) { t in 0.025 * exp(-t * 70) * (Double(r.next() % 2000) / 1000 - 1) }
                }
            }
        }
        // Gentle fade in and out.
        let fade = Int(1.5 * rate)
        for i in 0..<min(fade, frames) { let g = Float(i) / Float(fade); left[i] *= g; right[i] *= g }
        for i in 0..<min(fade, frames) { let j = frames - 1 - i, g = Float(i) / Float(fade); left[j] *= g; right[j] *= g }
        let peak = max(left.map(abs).max() ?? 1, right.map(abs).max() ?? 1)
        let gain = peak > 0 ? 0.7 / peak : 1
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else {
            throw CocoaError(.featureUnsupported)
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames {
            buffer.floatChannelData![0][i] = left[i] * gain
            buffer.floatChannelData![1][i] = right[i] * gain
        }
        try? FileManager.default.removeItem(at: url)
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }

    struct SplitMix {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }
}
