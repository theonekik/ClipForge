// Spike 3: on-device transcription with word timings (Apple SpeechAnalyzer),
// then captions built with the explainer skill's rules
// (≤ 2 lines, ≤ 42 characters a line, ≥ 1 s on screen).
//
// usage: spike-speech <audio-or-video> [--install] ["expected script"]
import AVFoundation
import ClipForgeCore
import CoreMedia
import Foundation
import Speech

let args = CommandLine.arguments
guard args.count >= 2 else { print("usage: spike-speech <audio> [--install] [\"expected script\"]"); exit(2) }
let input = URL(fileURLWithPath: args[1])
let mayInstall = args.contains("--install")
let expected = args.dropFirst(2).first { !$0.hasPrefix("--") }

struct Word { let text: String; let start: Double; let end: Double }

func normalise(_ s: String) -> [String] {
    s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
}

/// Word error rate by edit distance.
func wer(_ ref: [String], _ hyp: [String]) -> Double {
    var d = Array(0...hyp.count)
    for i in 1...max(1, ref.count) where !ref.isEmpty {
        var prev = d[0]; d[0] = i
        for j in 1...max(1, hyp.count) where !hyp.isEmpty {
            let tmp = d[j]
            d[j] = min(d[j] + 1, d[j - 1] + 1, prev + (ref[i - 1] == hyp[j - 1] ? 0 : 1))
            prev = tmp
        }
    }
    return ref.isEmpty ? 0 : Double(d[hyp.count]) / Double(ref.count)
}

func srtTime(_ t: Double) -> String {
    let ms = Int((t * 1000).rounded())
    return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
}

/// Groups words into caption cues: ≤ 42 chars a line, ≤ 2 lines, ≥ 1 s.
func captions(_ words: [Word]) -> [(start: Double, end: Double, lines: [String])] {
    var cues: [(Double, Double, [String])] = []
    var lines: [String] = [""], first: Word?
    for w in words {
        if first == nil { first = w }
        let candidate = lines[lines.count - 1].isEmpty ? w.text : lines[lines.count - 1] + " " + w.text
        if candidate.count <= 42 { lines[lines.count - 1] = candidate }
        else if lines.count < 2 { lines.append(w.text) }
        else {
            cues.append((first!.start, 0, lines)); lines = [w.text]; first = w
        }
        let ends = w.text.last.map { ".?!".contains($0) } ?? false
        if ends { cues.append((first!.start, w.end, lines)); lines = [""]; first = nil }
    }
    if let f = first { cues.append((f.start, words.last!.end, lines)) }
    // Fill missing ends, enforce ≥ 1 s, never overlap the next cue.
    for i in cues.indices {
        let next = i + 1 < cues.count ? cues[i + 1].0 : .infinity
        var end = cues[i].1 == 0 ? next - 0.05 : cues[i].1
        end = min(max(end, cues[i].0 + 1.0), next - 0.05)
        cues[i].1 = end
    }
    return cues.map { ($0.0, $0.1, $0.2) }
}

Spike.run {
    let locale = Locale(identifier: "en-US")
    let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                                        attributeOptions: [.audioTimeRange])
    let status = await AssetInventory.status(forModules: [transcriber])
    Spike.log("speech model status for \(locale.identifier): \(status)")
    if status != .installed {
        guard mayInstall else {
            Spike.log("The on-device English speech model is not installed. Rerun with --install to let macOS download it.")
            return
        }
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            Spike.log("installing speech model…")
            try await request.downloadAndInstall()
        }
    }

    let start = Date()
    let file = try AVAudioFile(forReading: input)
    let audioSeconds = Double(file.length) / file.processingFormat.sampleRate
    let analyzer = SpeechAnalyzer(modules: [transcriber])

    let collect = Task {
        var words: [Word] = []
        for try await result in transcriber.results where result.isFinal {
            for run in result.text.runs {
                guard let range = run.audioTimeRange else { continue }
                let text = String(result.text[run.range].characters).trimmingCharacters(in: .whitespaces)
                if text.isEmpty { continue }
                words.append(Word(text: text, start: range.start.seconds, end: range.end.seconds))
            }
        }
        return words
    }
    if let last = try await analyzer.analyzeSequence(from: file) {
        try await analyzer.finalizeAndFinish(through: last)
    } else {
        await analyzer.cancelAndFinishNow()
    }
    let words = try await collect.value
    let elapsed = Date().timeIntervalSince(start)

    Spike.log(String(format: "transcribed %.1f s of audio in %.2f s (%.0fx realtime), %d timed runs, peak app memory %.0f MB",
                     audioSeconds, elapsed, audioSeconds / elapsed, words.count, MemoryProbe.footprintMB()))
    let transcript = words.map(\.text).joined(separator: " ")
    Spike.log("transcript: \(transcript)")
    let monotonic = zip(words, words.dropFirst()).allSatisfy { $0.start <= $1.start && $0.end <= $1.end + 0.001 }
    Spike.log(String(format: "timings monotonic: %@; first word %.2f s, last word ends %.2f s (audio %.2f s)",
                     monotonic ? "yes" : "NO", words.first?.start ?? -1, words.last?.end ?? -1, audioSeconds))
    if let expected {
        Spike.log(String(format: "word error rate vs script: %.1f%%", wer(normalise(expected), normalise(transcript)) * 100))
    }
    Spike.log("first runs: " + words.prefix(8).map { String(format: "%@ [%.2f–%.2f]", $0.text, $0.start, $0.end) }.joined(separator: ", "))

    let srt = captions(words).enumerated().map { i, c in
        "\(i + 1)\n\(srtTime(c.start)) --> \(srtTime(c.end))\n\(c.lines.joined(separator: "\n"))\n"
    }.joined(separator: "\n")
    let srtURL = Spike.out.appendingPathComponent(input.deletingPathExtension().lastPathComponent + ".srt")
    try srt.write(to: srtURL, atomically: true, encoding: .utf8)
    Spike.log("captions → \(srtURL.path)\n\(srt)")
}
