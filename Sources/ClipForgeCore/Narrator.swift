import AVFoundation
import CryptoKit
import Foundation

public enum NarrationError: Error, CustomStringConvertible {
    case failed(String)
    case allEnginesFailed([String])
    public var description: String {
        switch self {
        case .failed(let s): s
        case .allEnginesFailed(let reasons): "No speech engine could narrate this scene. " + reasons.joined(separator: "; ")
        }
    }
}

/// Generates narration with the project's voice, falling back through the
/// engines listed in Settings (by default Edge, then Gemini).
public struct Narrator: Sendable {
    public let settings: AppSettings
    public init(settings: AppSettings) { self.settings = settings }

    /// `fallback: false` keeps to the chosen voice (a voice track must be one
    /// voice throughout) and retries it after `retryDelays` instead.
    public func narrate(_ text: String, voice: VoiceChoice, into package: ProjectPackage, fallback: Bool = false,
                        retryDelays: [Double] = [3, 10, 30]) async throws -> Narration {
        try package.ensureFolders()
        // A project made with the retired Apple voice now speaks with Edge.
        var voice = voice
        if settings.engine(voice.engine) == nil, voice.engine == "apple" { voice = .standard }
        let attempts = fallback
            ? [voice] + settings.speechFallbacks.filter { $0 != voice.engine }.map { VoiceChoice(engine: $0) }
            : Array(repeating: voice, count: retryDelays.count + 1)
        var failures: [String] = []
        for (n, attempt) in attempts.enumerated() {
            if !fallback, n > 0 { try await Task.sleep(for: .seconds(retryDelays[n - 1])) }
            guard let engine = settings.engine(attempt.engine) else {
                failures.append("\(attempt.engine): not configured"); continue
            }
            guard engine.enabled else { failures.append("\(engine.name): turned off"); continue }
            if engine.isLocal, !(await SpeechSynthesizer(engine: engine).isRunning()) {
                failures.append("\(engine.name) isn't running. Open it, then try again"); continue
            }
            if engine.kind.needsKey, engine.apiKey == nil {
                failures.append("\(engine.name): no API key"); continue
            }
            do {
                let digest = SHA256.hash(data: Data((attempt.label + "\n" + text).utf8))
                    .prefix(8).map { String(format: "%02x", $0) }.joined()
                let base = package.media.appendingPathComponent("vo-\(digest)")
                // Same text and voice: reuse the clip instead of paying for it again.
                let cached = ["mp3", "m4a", "wav", "aiff"].map { base.appendingPathExtension($0) }
                    .first { FileManager.default.fileExists(atPath: $0.path) }
                var file: URL
                var duration: Double?
                if let cached {
                    file = cached
                    duration = try? await AVURLAsset(url: cached).load(.duration).seconds
                    if (duration ?? 0) <= 0.1 { try? FileManager.default.removeItem(at: cached); duration = nil }
                } else { file = base }
                if duration == nil {
                    file = try await SpeechSynthesizer(engine: engine).synthesize(text, voice: attempt.voice, to: base)
                    do {
                        duration = try await AVURLAsset(url: file).load(.duration).seconds
                        guard duration! > 0.1 else { throw NarrationError.failed("empty audio") }
                    } catch {
                        // A broken file must not be reused as a cached clip.
                        try? FileManager.default.removeItem(at: file)
                        throw error
                    }
                }
                return Narration(file: file.lastPathComponent, duration: duration!, sourceText: text, voice: voice,
                                 spokenBy: attempt, fallbackReason: failures.isEmpty ? nil : failures.joined(separator: "; "))
            } catch {
                failures.append("\(engine.name): \(error)")
            }
        }
        throw NarrationError.allEnginesFailed(failures)
    }
}

/// One engine's wire format. Writes the audio next to `base` with the right
/// extension and returns its URL.
public struct SpeechSynthesizer: Sendable {
    public let engine: SpeechEngine
    public init(engine: SpeechEngine) { self.engine = engine }

    public func synthesize(_ text: String, voice: String?, to base: URL) async throws -> URL {
        let voice = voice ?? engine.defaultVoice
        switch engine.kind {
        case .apple:
            let url = base.appendingPathExtension("aiff")
            var args = ["-o", url.path]
            if let voice { args += ["-v", voice] }
            try await Tool.run("/usr/bin/say", args + ["--", text])
            return url

        case .edge:
            guard let exe = Tool.find("edge-tts") else {
                throw NarrationError.failed("the free voice isn't set up yet: Settings → Voices → Set Up Free Voice")
            }
            let url = base.appendingPathExtension("mp3")
            let textFile = base.appendingPathExtension("txt")
            try text.write(to: textFile, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: textFile) }
            try await Tool.run(exe, ["--voice", voice ?? "en-US-AndrewMultilingualNeural",
                                     "--file", textFile.path, "--write-media", url.path])
            return url

        case .gemini:
            let url = base.appendingPathExtension("wav")
            try await gemini(text, voice: voice ?? "Kore").write(to: url, options: .atomic)
            return url

        case .openAISpeech:
            let url = base.appendingPathExtension("wav")
            try await openAISpeech(text, voice: voice ?? "alloy").write(to: url, options: .atomic)
            return url

        case .elevenLabs:
            guard let key = engine.apiKey else { throw NarrationError.failed("no API key") }
            guard let v = voice else { throw NarrationError.failed("choose an ElevenLabs voice") }
            let id = v.lastIndex(of: "#").map { String(v[v.index(after: $0)...]) } ?? v
            var request = URLRequest(url: URL(string: "https://api.elevenlabs.io/v1/text-to-speech/\(id)?output_format=mp3_44100_128")!)
            request.httpMethod = "POST"
            request.timeoutInterval = 180
            request.setValue(key, forHTTPHeaderField: "xi-api-key")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["text": text, "model_id": engine.model ?? "eleven_multilingual_v2"])
            let url = base.appendingPathExtension("mp3")
            try await HTTP.send(request).write(to: url, options: .atomic)
            return url

        case .fishAudio:
            guard let key = engine.apiKey else { throw NarrationError.failed("no API key") }
            guard let title = voice else { throw NarrationError.failed("choose a Fish Audio voice") }
            let fish = FishAudioTTS(apiKey: key, model: engine.model ?? "s3-pro")
            // Picked from the list: "Title#id". Typed by hand: a title in your account.
            let id: String
            if let hash = title.lastIndex(of: "#") { id = String(title[title.index(after: hash)...]) }
            else { id = try await fish.voice(titled: title).id }
            let url = base.appendingPathExtension("wav")
            try await fish.speech(text, voiceID: id).write(to: url, options: .atomic)
            return url
        }
    }

    /// Gemini TTS via the Interactions API; returns WAV (24 kHz mono 16-bit).
    private func gemini(_ text: String, voice: String) async throws -> Data {
        guard let key = engine.apiKey else { throw NarrationError.failed("no API key") }
        var request = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/interactions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "model": engine.model ?? "gemini-3.8-flash-tts",
            "input": [["type": "user_input", "content": [["type": "text", "text": text]]]],
            "response_format": ["type": "audio", "mime_type": "audio/wav"],
            "generation_config": ["speech_config": [["voice": voice]]],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data = try await HTTP.send(request)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let audio = (obj?["steps"] as? [[String: Any]] ?? [])
            .flatMap { $0["content"] as? [[String: Any]] ?? [] }
            .last { $0["type"] as? String == "audio" }
        guard let b64 = audio?["data"] as? String, let wav = Data(base64Encoded: b64) else {
            throw NarrationError.failed("Gemini returned no audio")
        }
        return wav
    }

    /// OpenAI-style `POST {base}/audio/speech`.
    private func openAISpeech(_ text: String, voice: String) async throws -> Data {
        guard let base = engine.baseURL.flatMap(URL.init(string:)) else { throw NarrationError.failed("no server address") }
        var request = URLRequest(url: base.appendingPathComponent("audio/speech"))
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = engine.apiKey { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        var body: [String: Any] = ["input": text, "voice": voice, "response_format": "wav"]
        if let model = engine.model, !model.isEmpty { body["model"] = model }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await HTTP.send(request)
    }

    // MARK: Voices

    /// The voices this engine offers, best effort (empty if they can't be listed).
    public func voices(language: String = "en") async -> [String] {
        switch engine.kind {
        case .apple:
            guard let out = try? await Tool.run("/usr/bin/say", ["-v", "?"]) else { return [] }
            return out.split(separator: "\n").compactMap { line in
                guard let m = line.firstMatch(of: /^(.+?)\s+([a-z]{2,3})_[A-Z0-9]+\s+#/),
                      m.2 == language else { return nil }
                return String(m.1)
            }
        case .edge:
            guard let exe = Tool.find("edge-tts"), let out = try? await Tool.run(exe, ["--list-voices"]) else { return [] }
            return out.split(separator: "\n").compactMap { line in
                let name = line.split(separator: " ").first.map(String.init) ?? ""
                return name.hasPrefix("\(language)-") && name.hasSuffix("Neural") ? name : nil
            }
        case .gemini:
            return Self.geminiVoices
        case .elevenLabs:
            return await voiceOptions(language: language).map(\.id)
        case .fishAudio:
            guard let key = engine.apiKey,
                  let all = try? await FishAudioTTS(apiKey: key, model: engine.model ?? "s3-pro").myVoices() else { return [] }
            return all.filter { $0.state == "trained" }.map(\.title)
        case .openAISpeech:
            guard let base = engine.baseURL.flatMap(URL.init(string:)) else { return [] }
            var request = URLRequest(url: base.appendingPathComponent("audio/voices"))
            request.timeoutInterval = 5
            if let key = engine.apiKey { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
            guard let data = try? await HTTP.send(request),
                  let obj = try? JSONSerialization.jsonObject(with: data) else { return [] }
            let list = (obj as? [[String: Any]])
                ?? ((obj as? [String: Any])?["voices"] as? [[String: Any]])
                ?? ((obj as? [String: Any])?["data"] as? [[String: Any]]) ?? []
            let names = list.compactMap { ($0["voice_id"] ?? $0["id"] ?? $0["name"]) as? String }
            return names.isEmpty ? ((obj as? [String: Any])?["voices"] as? [String] ?? []) : names
        }
    }

    public static let geminiVoices = [
        "Zephyr", "Puck", "Charon", "Kore", "Fenrir", "Leda", "Orus", "Aoede", "Callirrhoe", "Autonoe",
        "Enceladus", "Iapetus", "Umbriel", "Algieba", "Despina", "Erinome", "Algenib", "Rasalgethi",
        "Laomedeia", "Achernar", "Alnilam", "Schedar", "Gacrux", "Pulcherrima", "Achird", "Zubenelgenubi",
        "Vindemiatrix", "Sadachbia", "Sadaltager", "Sulafat",
    ]
}

// MARK: - Helpers

enum HTTP {
    static func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw NarrationError.failed("HTTP \(code): \(String(decoding: data.prefix(300), as: UTF8.self))")
        }
        return data
    }
}

/// Runs command-line tools. Apps launched from Finder get a minimal PATH, so
/// common install locations are searched explicitly.
public enum Tool {
    public static func find(_ name: String) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        // pip --user puts tools in ~/Library/Python/<version>/bin.
        let userPython = ((try? FileManager.default.contentsOfDirectory(atPath: "\(home)/Library/Python")) ?? [])
            .sorted(by: >).map { "\(home)/Library/Python/\($0)/bin" }
        let dirs = path + ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin"] + userPython
        return dirs.map { "\($0)/\(name)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Runs to completion; returns stdout. Output goes through temporary files
    /// so a chatty tool can't fill a pipe and stall.
    @discardableResult
    public static func run(_ executable: String, _ arguments: [String]) async throws -> String {
        let tmp = FileManager.default.temporaryDirectory
        let outURL = tmp.appendingPathComponent("cf-\(UUID().uuidString).out")
        let errURL = tmp.appendingPathComponent("cf-\(UUID().uuidString).err")
        FileManager.default.createFile(atPath: outURL.path, contents: nil)
        FileManager.default.createFile(atPath: errURL.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: outURL); try? FileManager.default.removeItem(at: errURL) }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        p.standardOutput = try FileHandle(forWritingTo: outURL)
        p.standardError = try FileHandle(forWritingTo: errURL)
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            p.terminationHandler = { _ in c.resume() }
            do { try p.run() } catch { p.terminationHandler = nil; c.resume(throwing: error) }
        }
        guard p.terminationStatus == 0 else {
            let err = (try? String(contentsOf: errURL, encoding: .utf8)) ?? ""
            let name = URL(fileURLWithPath: executable).lastPathComponent
            throw NarrationError.failed("\(name) failed: \(err.split(separator: "\n").last ?? "exit \(p.terminationStatus)")")
        }
        return (try? String(contentsOf: outURL, encoding: .utf8)) ?? ""
    }
}
