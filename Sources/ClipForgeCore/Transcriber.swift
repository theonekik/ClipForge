import AVFoundation
import Foundation
import Speech

/// On-device transcription with word timings (Apple SpeechAnalyzer). Nothing
/// leaves the Mac; the English model ships with macOS or downloads once.
public enum Transcriber {
    public enum Failure: Error, CustomStringConvertible {
        case modelMissing, noAudio
        public var description: String {
            switch self {
            case .modelMissing: "The on-device speech model isn't installed yet."
            case .noAudio: "This video has no audio track."
            }
        }
    }

    public static func transcribe(_ media: URL, locale: Locale = Locale(identifier: "en-US"),
                                  allowModelDownload: Bool = true) async throws -> [TimedWord] {
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                                            attributeOptions: [.audioTimeRange])
        if await AssetInventory.status(forModules: [transcriber]) != .installed {
            guard allowModelDownload else { throw Failure.modelMissing }
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await request.downloadAndInstall()
            }
        }
        // SpeechAnalyzer reads audio files; pull the track out of a movie first.
        let audioURL = try await extractAudio(media)
        defer { if audioURL != media { try? FileManager.default.removeItem(at: audioURL) } }

        let file = try AVAudioFile(forReading: audioURL)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let collect = Task {
            var words: [TimedWord] = []
            for try await result in transcriber.results where result.isFinal {
                for run in result.text.runs {
                    guard let range = run.audioTimeRange else { continue }
                    let text = String(result.text[run.range].characters).trimmingCharacters(in: .whitespaces)
                    if !text.isEmpty { words.append(TimedWord(text: text, start: range.start.seconds, end: range.end.seconds)) }
                }
            }
            return words
        }
        if let last = try await analyzer.analyzeSequence(from: file) {
            try await analyzer.finalizeAndFinish(through: last)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        return try await collect.value
    }

    private static func extractAudio(_ media: URL) async throws -> URL {
        let ext = media.pathExtension.lowercased()
        if ["wav", "aiff", "aif", "caf", "m4a", "mp3"].contains(ext) { return media }
        let asset = AVURLAsset(url: media)
        guard try await !asset.loadTracks(withMediaType: .audio).isEmpty else { throw Failure.noAudio }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("cf-audio-\(UUID().uuidString).m4a")
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw Failure.noAudio
        }
        try await session.export(to: out, as: .m4a)
        return out
    }
}

/// Caption cues from timed words: short phrases that break at sentence ends,
/// commas and pauses, sized for the frame (narrow frames get shorter cues).
public enum CaptionBuilder {
    public struct Cue: Codable, Hashable, Sendable {
        public var start: Double
        public var end: Double
        public var words: [TimedWord]
    }

    public static func cues(_ words: [TimedWord], maxChars: Int) -> [Cue] {
        var cues: [Cue] = []
        var current: [TimedWord] = []
        func flush() { if !current.isEmpty { cues.append(Cue(start: current[0].start, end: current.last!.end, words: current)); current = [] } }
        for (i, w) in words.enumerated() {
            let length = current.map(\.text.count).reduce(0, +) + current.count + w.text.count
            if !current.isEmpty && length > maxChars { flush() }
            current.append(w)
            let next = i + 1 < words.count ? words[i + 1] : nil
            let pause = next.map { $0.start - w.end } ?? 1
            let punct = w.text.last.map { ".?!,;:".contains($0) } ?? false
            if punct || pause > 0.35 { flush() }
        }
        flush()
        // Hold each cue until the next starts (up to 0.6 s), and at least 0.7 s.
        for i in cues.indices {
            let next = i + 1 < cues.count ? cues[i + 1].start : .infinity
            cues[i].end = min(max(cues[i].end + 0.25, cues[i].start + 0.7), next, cues[i].end + 0.6)
        }
        return cues
    }
}
