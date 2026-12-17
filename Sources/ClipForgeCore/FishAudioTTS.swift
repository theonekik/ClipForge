import Foundation

/// Fish Audio text-to-speech (https://docs.fish.audio): an optional cloud voice
/// provider. Voices are Fish "models" identified by id; the user's own voices
/// can be found by title. Audio comes back as raw bytes.
public struct FishAudioTTS: Sendable {
    public struct Voice: Sendable { public let id: String; public let title: String; public let state: String }

    public enum FishError: Error, CustomStringConvertible {
        case http(Int, String)
        case voiceNotFound(String, available: [String])
        public var description: String {
            switch self {
            case .http(let code, let body): "Fish Audio HTTP \(code): \(body.prefix(300))"
            case .voiceNotFound(let t, let available):
                "no Fish Audio voice titled \"\(t)\" in your account (found: \(available.joined(separator: ", ")))"
            }
        }
    }

    private let apiKey: String
    /// Fish TTS model family sent in the `model` header (s3-pro by default).
    public let model: String
    private let base = URL(string: "https://api.fish.audio")!

    public init(apiKey: String, model: String = "s3-pro") {
        self.apiKey = apiKey; self.model = model
    }

    /// The account's own voices, optionally filtered by title.
    public func myVoices(title: String? = nil) async throws -> [Voice] {
        var c = URLComponents(url: base.appendingPathComponent("model"), resolvingAgainstBaseURL: false)!
        c.queryItems = [.init(name: "self", value: "true"), .init(name: "page_size", value: "100")]
        if let title { c.queryItems?.append(.init(name: "title", value: title)) }
        var request = URLRequest(url: c.url!)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        try check(response, data)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (obj?["items"] as? [[String: Any]] ?? []).compactMap {
            guard let id = $0["_id"] as? String else { return nil }
            return Voice(id: id, title: $0["title"] as? String ?? "", state: $0["state"] as? String ?? "")
        }
    }

    /// Resolves a voice by title among the account's voices, ignoring case and
    /// treating spaces, hyphens and underscores alike ("kik_voice" finds "kik-voice").
    public func voice(titled title: String) async throws -> Voice {
        let key: (String) -> String = {
            $0.lowercased().replacingOccurrences(of: "[-_\\s]+", with: " ", options: .regularExpression)
        }
        let all = try await myVoices()
        if let v = all.first(where: { key($0.title) == key(title) }) { return v }
        throw FishError.voiceNotFound(title, available: all.map(\.title))
    }

    /// Synthesises `text` with the voice `voiceID`; returns WAV bytes (44.1 kHz, 16-bit mono).
    public func speech(_ text: String, voiceID: String, speed: Double = 1.0,
                       language: String? = "en") async throws -> Data {
        var request = URLRequest(url: base.appendingPathComponent("v1/tts"))
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(model, forHTTPHeaderField: "model")
        var body: [String: Any] = [
            "text": text, "reference_id": voiceID, "format": "wav",
            "latency": "normal", "normalize": true, "prosody": ["speed": speed],
        ]
        if let language { body["language"] = language }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        try check(response, data)
        return data
    }

    private func check(_ response: URLResponse, _ data: Data) throws {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw FishError.http(code, String(decoding: data, as: UTF8.self)) }
    }
}
