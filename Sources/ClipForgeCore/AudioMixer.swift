import AVFoundation
import Foundation

/// Mixes a faceless video's sound: the voice track, sound effects on cuts and
/// page events, and music ducked under the voice. The master is measured
/// (ITU-R BS.1770 integrated loudness), brought to the target (−14 LUFS for
/// YouTube and Shorts) and limited to −1 dBFS, then written as 48 kHz AAC.
/// Everything is synthesized or computed here, so the same plan always gives
/// the same file.
public enum AudioMixer {
    public static let sampleRate = 48_000.0

    /// A sound at a time: "pop", "whoosh", "tick", "ding", "thump" or "rise".
    public struct Cue: Codable, Hashable, Sendable {
        public var time: Double
        public var sound: String
        /// Level in dB relative to the voice.
        public var gain: Double
        /// -1 (left) to 1 (right); nil is centre.
        public var pan: Double?
        /// "end": the sound finishes at `time` (risers and swells lead into a hit).
        public var align: String?
        public init(time: Double, sound: String, gain: Double = -10, pan: Double? = nil, align: String? = nil) {
            self.time = time; self.sound = sound; self.gain = gain; self.pan = pan; self.align = align
        }
    }

    public struct Report: Sendable, CustomStringConvertible {
        public var loudness: Double
        public var peak: Double
        public var duration: Double
        public var description: String {
            String(format: "%.1f LUFS, peak %.1f dBFS, %.1f s", loudness, peak, duration)
        }
    }

    /// Stereo float audio, one array per channel.
    typealias Stereo = [[Float]]

    public static func mix(voice: URL, duration: Double, cues: [Cue], music: URL?, musicLevel: Double,
                           loudness target: Double, to out: URL) throws -> Report {
        let frames = Int((duration * sampleRate).rounded(.up))
        var mixed = try read(voice, frames: frames)
        let voiceLoudness = integratedLoudness(mixed)
        let voiceRef = voiceLoudness.isFinite ? voiceLoudness : -23

        // Sound effects, each set relative to the voice's loudness.
        var made: [String: (sound: [Float], loudness: Double)] = [:]
        for cue in cues {
            if made[cue.sound] == nil, let s = effect(cue.sound) { made[cue.sound] = (s, loudness(of: s)) }
            guard let (sound, loud) = made[cue.sound] else { continue }
            let level = Float(pow(10, (voiceRef + cue.gain - loud) / 20))
            let pan = Float(max(-1, min(1, cue.pan ?? 0)))
            let l = level * min(1, 1 - pan), r = level * min(1, 1 + pan)
            let start = Int(cue.time * sampleRate) - (cue.align == "end" ? sound.count : 0)
            for i in 0..<sound.count where start + i >= 0 && start + i < frames {
                mixed[0][start + i] += sound[i] * l
                mixed[1][start + i] += sound[i] * r
            }
        }

        // Music, looped to length, set `musicLevel` dB under the voice and
        // lifted 6 dB where the voice pauses.
        if let music {
            var bed = try read(music, frames: frames, loop: true)
            let musicLoudness = integratedLoudness(bed)
            if musicLoudness.isFinite {
                let base = (voiceRef + musicLevel) - musicLoudness
                let duck = duckingCurve(voice: mixed, frames: frames, base: base, lift: 6)
                // Fade the bed in over 1 s and out over 2 s.
                let fadeIn = Int(sampleRate), fadeOut = Int(2 * sampleRate)
                for i in 0..<frames {
                    var g = duck[i]
                    if i < fadeIn { g *= Float(i) / Float(fadeIn) }
                    if frames - i < fadeOut { g *= Float(frames - i) / Float(fadeOut) }
                    mixed[0][i] += bed[0][i] * g
                    mixed[1][i] += bed[1][i] * g
                }
            }
            bed = []
        }

        // Master: gain to target, then limit.
        let measured = integratedLoudness(mixed)
        if measured.isFinite {
            let g = Float(pow(10, (target - measured) / 20))
            for c in 0..<2 { for i in 0..<frames { mixed[c][i] *= g } }
        }
        limit(&mixed, ceiling: Float(pow(10, -2.0 / 20)))  // AAC adds up to ~1 dB of overshoot
        try write(mixed, to: out)
        let peak = mixed.map { $0.reduce(Float(0)) { max($0, abs($1)) } }.max() ?? 0
        return Report(loudness: integratedLoudness(mixed), peak: 20 * log10(Double(max(peak, 1e-9))), duration: duration)
    }

    // MARK: Reading and writing

    static var stereoFormat: AVAudioFormat {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 2, interleaved: false)!
    }

    /// Reads a file as 48 kHz stereo, padded with silence (or looped) to `frames`.
    static func read(_ url: URL, frames: Int, loop: Bool = false) throws -> Stereo {
        let file = try AVAudioFile(forReading: url)
        let target = stereoFormat
        guard let converter = AVAudioConverter(from: file.processingFormat, to: target) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if file.processingFormat.channelCount == 1 { converter.channelMap = [0, 0] }
        var source: Stereo = [[], []]
        let chunk: AVAudioFrameCount = 32_768
        var done = false
        while !done {
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: chunk) else { break }
            var error: NSError?
            let status = converter.convert(to: out, error: &error) { packets, status in
                guard let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: packets),
                      (try? file.read(into: input, frameCount: packets)) != nil, input.frameLength > 0 else {
                    status.pointee = .endOfStream; return nil
                }
                status.pointee = .haveData
                return input
            }
            if let error { throw error }
            let n = Int(out.frameLength)
            for c in 0..<2 { source[c].append(contentsOf: UnsafeBufferPointer(start: out.floatChannelData![c], count: n)) }
            if status == .endOfStream || status == .error || n == 0 { done = true }
        }
        let have = source[0].count
        var result: Stereo = [[Float](repeating: 0, count: frames), [Float](repeating: 0, count: frames)]
        guard have > 0 else { return result }
        for c in 0..<2 {
            if loop {
                for i in 0..<frames { result[c][i] = source[c][i % have] }
            } else {
                let n = min(have, frames)
                result[c].replaceSubrange(0..<n, with: source[c][0..<n])
            }
        }
        return result
    }

    static func write(_ audio: Stereo, to url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let chunk = 32_768
        var i = 0
        while i < audio[0].count {
            let n = min(chunk, audio[0].count - i)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: stereoFormat, frameCapacity: AVAudioFrameCount(n)) else { break }
            buffer.frameLength = AVAudioFrameCount(n)
            for c in 0..<2 {
                audio[c].withUnsafeBufferPointer { src in
                    buffer.floatChannelData![c].update(from: src.baseAddress! + i, count: n)
                }
            }
            try file.write(from: buffer)
            i += n
        }
    }

    // MARK: Loudness (ITU-R BS.1770-4, 48 kHz)

    /// Integrated loudness in LUFS, gated (−70 LUFS absolute, −10 LU relative).
    public static func integratedLoudness(_ audio: [[Float]]) -> Double {
        let n = audio.first?.count ?? 0
        guard n > Int(0.4 * sampleRate) else { return -.infinity }
        // K-weighting: high shelf, then high pass.
        let shelf = Biquad(b: [1.53512485958697, -2.69169618940638, 1.19839281085285],
                           a: [-1.69065929318241, 0.73248077421585])
        let highpass = Biquad(b: [1, -2, 1], a: [-1.99004745483398, 0.99007225036621])
        let step = Int(0.1 * sampleRate)
        let steps = n / step
        var power = [Double](repeating: 0, count: steps)
        for channel in audio {
            var s = shelf, h = highpass
            for k in 0..<steps {
                var sum = 0.0
                for i in (k * step)..<((k + 1) * step) {
                    let y = h.run(s.run(Double(channel[i])))
                    sum += y * y
                }
                power[k] += sum / Double(step)
            }
        }
        // 400 ms blocks overlapping by 75 %.
        var blocks: [Double] = []
        if steps >= 4 { for k in 0...(steps - 4) { blocks.append((power[k] + power[k + 1] + power[k + 2] + power[k + 3]) / 4) } }
        func lufs(_ p: Double) -> Double { -0.691 + 10 * log10(max(p, 1e-12)) }
        let absolute = blocks.filter { lufs($0) > -70 }
        guard !absolute.isEmpty else { return -.infinity }
        let relative = lufs(absolute.reduce(0, +) / Double(absolute.count)) - 10
        let gated = absolute.filter { lufs($0) > relative }
        guard !gated.isEmpty else { return -.infinity }
        return lufs(gated.reduce(0, +) / Double(gated.count))
    }

    struct Biquad {
        let b: [Double], a: [Double]
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
        init(b: [Double], a: [Double]) { self.b = b; self.a = a }
        mutating func run(_ x: Double) -> Double {
            let y = b[0] * x + b[1] * x1 + b[2] * x2 - a[0] * y1 - a[1] * y2
            x2 = x1; x1 = x; y2 = y1; y1 = y
            return y
        }
    }

    // MARK: Ducking and limiting

    /// Music gain per sample: `base` dB under speech, `lift` dB more in pauses
    /// longer than 0.35 s, eased so it never pumps.
    static func duckingCurve(voice: Stereo, frames: Int, base: Double, lift: Double) -> [Float] {
        let block = Int(0.01 * sampleRate)
        let blocks = frames / block + 1
        var active = [Bool](repeating: false, count: blocks)
        for k in 0..<blocks {
            var sum: Float = 0
            let a = k * block, b = min(frames, a + block)
            if a >= b { continue }
            for i in a..<b { sum += voice[0][i] * voice[0][i] }
            active[k] = sqrt(sum / Float(b - a)) > 0.01
        }
        // Hold speech over short gaps (0.35 s) so music only rises in real pauses.
        let hold = 35
        var held = active
        var last = -hold - 1
        for k in 0..<blocks { if active[k] { last = k }; if k - last <= hold { held[k] = true } }
        last = blocks + hold + 1
        for k in stride(from: blocks - 1, through: 0, by: -1) { if active[k] { last = k }; if last - k <= hold / 3 { held[k] = true } }
        var gainDB = [Double](repeating: base, count: blocks)
        var g = base
        for k in 0..<blocks {
            let want = held[k] ? base : base + lift
            g += (want - g) * (want < g ? 0.25 : 0.03)   // duck fast, recover slowly
            gainDB[k] = g
        }
        var out = [Float](repeating: 0, count: frames)
        for i in 0..<frames { out[i] = Float(pow(10, gainDB[min(blocks - 1, i / block)] / 20)) }
        return out
    }

    /// Look-ahead peak limiter: gain falls over 5 ms before a peak and
    /// recovers over 150 ms, so nothing passes `ceiling`.
    static func limit(_ audio: inout Stereo, ceiling: Float) {
        let n = audio[0].count
        guard n > 0 else { return }
        var need = [Float](repeating: 1, count: n)
        for i in 0..<n {
            let p = max(abs(audio[0][i]), abs(audio[1][i]))
            if p > ceiling { need[i] = ceiling / p }
        }
        let attack = Int(0.005 * sampleRate)
        let attackStep: Float = 1 / Float(attack), releaseStep: Float = 1 / Float(0.15 * sampleRate)
        var g = need
        for i in stride(from: n - 2, through: 0, by: -1) { g[i] = min(g[i], g[i + 1] + attackStep) }
        for i in 1..<n { g[i] = min(g[i], g[i - 1] + releaseStep) }
        for c in 0..<2 { for i in 0..<n { audio[c][i] *= g[i] } }
    }

    // MARK: Sound effects

    public static let effects = ["pop", "whoosh", "tick", "ding", "thump", "rise", "riser", "impact", "boom", "subdrop",
                                 "glitch", "swell", "shutter", "snap", "shimmer", "chime", "blip", "key", "paper", "flash"]

    /// Approximate loudness of an effect at unit level, so cue gains are
    /// relative to the voice.
    static func effectLoudness(_ name: String) -> Double { effect(name).map(loudness(of:)) ?? 0 }

    static func loudness(of s: [Float]) -> Double {
        let padded = s + [Float](repeating: 0, count: max(0, Int(0.5 * sampleRate) - s.count))
        let l = integratedLoudness([padded, padded])
        return l.isFinite ? l : -20
    }

    /// Short synthesized effects (mono), the same every time.
    static func effect(_ name: String) -> [Float]? {
        let sr = sampleRate
        func samples(_ seconds: Double, _ f: (Double) -> Double) -> [Float] {
            (0..<Int(seconds * sr)).map { Float(f(Double($0) / sr)) }
        }
        var seed: UInt32 = 0x9E3779B9
        func noise() -> Double { seed = seed &* 1_664_525 &+ 1_013_904_223; return Double(seed) / Double(UInt32.max) * 2 - 1 }
        switch name {
        case "pop":
            var phase = 0.0
            return samples(0.09) { t in
                phase += 2 * .pi * (240 + 520 * exp(-t * 60)) / sr
                return sin(phase) * exp(-t * 45) * min(1, t * 2000)
            }
        case "tick":
            return samples(0.025) { t in sin(2 * .pi * 2200 * t) * exp(-t * 260) * min(1, t * 4000) }
        case "ding":
            return samples(0.7) { t in
                (sin(2 * .pi * 1320 * t) + 0.35 * sin(2 * .pi * 2640 * t) + 0.15 * sin(2 * .pi * 3960 * t))
                    * exp(-t * 6) * min(1, t * 1500) * 0.6
            }
        case "thump":
            var phase = 0.0
            return samples(0.25) { t in
                phase += 2 * .pi * (55 + 90 * exp(-t * 30)) / sr
                return sin(phase) * exp(-t * 16) * min(1, t * 1500)
            }
        case "impact":
            // A low hit with a noisy crack on top and a long tail.
            var phase = 0.0
            return samples(1.4) { t in
                phase += 2 * .pi * (48 + 120 * exp(-t * 18)) / sr
                let body = sin(phase) * exp(-t * 3.2)
                let crack = noise() * exp(-t * 40) * 0.6
                return (body + crack) * min(1, t * 3000)
            }
        case "boom":
            var phase = 0.0
            return samples(2.6) { t in
                phase += 2 * .pi * (36 + 60 * exp(-t * 6)) / sr
                return (sin(phase) + 0.3 * sin(2 * phase)) * exp(-t * 1.4) * min(1, t * 800)
            }
        case "subdrop":
            var phase = 0.0
            return samples(1.6) { t in
                phase += 2 * .pi * (30 + 80 * exp(-t * 2.5)) / sr
                return sin(phase) * exp(-t * 1.8) * min(1, t * 400)
            }
        case "glitch":
            // Bit-crushed, sample-held noise and tone in short bursts.
            var held = 0.0, count = 0
            return samples(0.32) { t in
                if count == 0 { held = noise() * 0.7 + sin(2 * .pi * 180 * t) * 0.5; count = Int(sr / 1800) }
                count -= 1
                let gate = (Int(t * 38) % 3 == 1) ? 0.15 : 1.0
                return (held * 8).rounded() / 8 * gate * exp(-t * 4)
            }
        case "swell":
            // A reverse cymbal: noise and a soft tone growing into the hit.
            var y1 = 0.0
            return samples(1.6) { t in
                let u = t / 1.6
                y1 = y1 * 0.6 + noise() * 0.4
                return (noise() - y1 + 0.3 * sin(2 * .pi * 440 * t)) * pow(u, 3) * (u < 0.98 ? 1 : (1 - u) / 0.02) * 0.8
            }
        case "shutter":
            // Two quick mechanical clicks with a ring near 7 kHz.
            return samples(0.09) { t in
                func click(_ at: Double) -> Double {
                    let d = t - at
                    return d < 0 ? 0 : (noise() * 0.5 + sin(2 * .pi * 7000 * d)) * exp(-d * 420)
                }
                return click(0) + 0.7 * click(0.045)
            }
        case "snap":
            return samples(0.06) { t in (noise() * 0.6 + sin(2 * .pi * 1600 * t)) * exp(-t * 160) * min(1, t * 6000) }
        case "shimmer":
            // An airy sparkle: high partials fading in and out.
            let notes = [1760.0, 2217.5, 2637.0, 3520.0]
            return samples(2.0) { t in
                let env = sin(.pi * min(1, t / 2.0))
                return notes.enumerated().reduce(0.0) { sum, n in
                    sum + sin(2 * .pi * n.element * t + Double(n.offset)) * (0.5 + 0.5 * sin(2 * .pi * (3 + Double(n.offset)) * t))
                } * env * 0.18
            }
        case "chime":
            return samples(1.0) { t in
                let a = sin(2 * .pi * 1318.5 * t) * exp(-t * 5)
                let b = t > 0.12 ? sin(2 * .pi * 1975.5 * (t - 0.12)) * exp(-(t - 0.12) * 4.5) : 0
                return (a + b) * 0.5 * min(1, t * 2000)
            }
        case "blip":
            return samples(0.07) { t in sin(2 * .pi * 1046.5 * t) * exp(-t * 60) * min(1, t * 3000) }
        case "key":
            return samples(0.035) { t in (noise() * 0.7 + sin(2 * .pi * 3200 * t) * 0.4) * exp(-t * 220) }
        case "paper":
            var y1 = 0.0
            return samples(0.35) { t in
                y1 = y1 * 0.85 + noise() * 0.15
                return (noise() - y1) * sin(.pi * t / 0.35) * (0.6 + 0.4 * sin(2 * .pi * 23 * t))
            }
        case "flash":
            // The bright "whoomp" under a white flash: a short airy burst.
            var y1 = 0.0
            return samples(0.22) { t in
                y1 = y1 * 0.3 + noise() * 0.7
                return y1 * exp(-t * 18) * min(1, t * 900) + sin(2 * .pi * 90 * t) * exp(-t * 25) * 0.5
            }
        case "whoosh", "rise", "riser":
            let length = name == "whoosh" ? 0.45 : name == "riser" ? 2.0 : 1.2
            // Noise through a swept two-pole band-pass.
            var y1 = 0.0, y2 = 0.0
            return samples(length) { t in
                let u = t / length
                let centre = name == "whoosh" ? 500 + 2500 * sin(.pi * u) : 300 + 3000 * u * u
                let r = 0.985, w = 2 * .pi * centre / sr
                let y = noise() * (1 - r) + 2 * r * cos(w) * y1 - r * r * y2
                y2 = y1; y1 = y
                let env = name == "whoosh" ? sin(.pi * u) * sin(.pi * u) : pow(u, 2) * (u < 0.95 ? 1 : (1 - u) / 0.05)
                return y * env * 6
            }
        default:
            return nil
        }
    }
}
