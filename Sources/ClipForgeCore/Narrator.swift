import AVFoundation
import CryptoKit
import Foundation

public enum NarrationError: Error, CustomStringConvertible {
    case missingKey(String)
    case synthesis(String)
    public var description: String {
        switch self {
        case .missingKey(let s): s
        case .synthesis(let s): "narration failed: \(s)"
        }
    }
}

/// Generates narration audio for a scene's script with the project's voice.
public struct Narrator: Sendable {
    public let voice: VoiceChoice
    public init(voice: VoiceChoice) { self.voice = voice }

    /// Writes the audio into the package's media folder and returns its record.
    public func narrate(_ text: String, into package: ProjectPackage) async throws -> Narration {
        try package.ensureFolders()
        let digest = SHA256.hash(data: Data((voice.label + "\n" + text).utf8))
            .prefix(8).map { String(format: "%02x", $0) }.joined()
        let file: URL
        switch voice.provider {
        case .apple:
            file = package.media.appendingPathComponent("vo-\(digest).aiff")
            try await say(text, to: file)
        case .fishAudio:
            guard let key = Secrets.value(.fishAudio) else {
                throw NarrationError.missingKey("Add your Fish Audio API key in Settings to use \(voice.name ?? "this voice").")
            }
            let fish = FishAudioTTS(apiKey: key)
            let resolved = try await fish.voice(titled: voice.name ?? "")
            file = package.media.appendingPathComponent("vo-\(digest).wav")
            try await fish.speech(text, voiceID: resolved.id).write(to: file, options: .atomic)
        }
        let duration = try await AVURLAsset(url: file).load(.duration).seconds
        return Narration(file: file.lastPathComponent, duration: duration, sourceText: text, voice: voice)
    }

    /// Apple's on-device voice via `say` (no network, no cost).
    private func say(_ text: String, to url: URL) async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        var args = ["-o", url.path]
        if let name = voice.name { args += ["-v", name] }
        p.arguments = args + ["--", text]
        let err = Pipe()
        p.standardError = err
        try p.run()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            p.terminationHandler = { _ in c.resume() }
        }
        guard p.terminationStatus == 0 else {
            throw NarrationError.synthesis(String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
        }
    }

    /// Voices offered in the app: the Apple system voice and the user's Fish Audio voices.
    public static func availableVoices() async -> [VoiceChoice] {
        var voices: [VoiceChoice] = [.appleDefault]
        if let key = Secrets.value(.fishAudio),
           let fish = try? await FishAudioTTS(apiKey: key).myVoices() {
            voices += fish.filter { $0.state == "trained" }.map { VoiceChoice(provider: .fishAudio, name: $0.title) }
        }
        return voices
    }
}
