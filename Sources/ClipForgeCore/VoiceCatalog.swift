import Foundation

/// One voice a speech engine offers, with what helps you pick it.
public struct VoiceOption: Identifiable, Hashable, Sendable {
    /// What goes in `VoiceChoice.voice`.
    public var id: String
    public var name: String
    /// "Female · US · Friendly, Positive", "Firm", "Your voice".
    public var detail: String
    public var group: String

    public init(id: String, name: String, detail: String = "", group: String = "") {
        self.id = id; self.name = name; self.detail = detail; self.group = group
    }

    /// A Fish voice is stored as "Title#id" so it shows by name and plays by id.
    public static func displayName(_ voice: String) -> String {
        if let hash = voice.lastIndex(of: "#") { return String(voice[..<hash]) }
        // Edge ids: "en-US-AndrewMultilingualNeural" → "Andrew (multilingual), US".
        let parts = voice.split(separator: "-")
        if voice.hasSuffix("Neural"), parts.count >= 3 {
            let name = parts[2...].joined(separator: "-").dropLast("Neural".count)
                .replacingOccurrences(of: "Multilingual", with: " (multilingual)")
            return "\(name), \(parts[1])"
        }
        return voice
    }
}

extension SpeechSynthesizer {
    /// Every voice this engine can use, with details. Best effort: empty if
    /// the engine can't be reached.
    public func voiceOptions(language: String = "en") async -> [VoiceOption] {
        switch engine.kind {
        case .apple:
            return []
        case .edge:
            guard let exe = Tool.find("edge-tts"), let out = try? await Tool.run(exe, ["--list-voices"]) else { return [] }
            return Self.parseEdge(out, language: language)
        case .gemini:
            return Self.geminiStyles.map { VoiceOption(id: $0.0, name: $0.0, detail: $0.1, group: "Gemini voices") }
        case .fishAudio:
            guard let key = engine.apiKey else { return [] }
            let fish = FishAudioTTS(apiKey: key, model: engine.model ?? "s3-pro")
            let mine = ((try? await fish.myVoices()) ?? []).filter { $0.state == "trained" }
                .map { VoiceOption(id: "\($0.title)#\($0.id)", name: $0.title, detail: "Your voice", group: "Your voices") }
            var seen = Set<String>()
            let popular = ((try? await fish.popularVoices(language: language)) ?? [])
                .filter { seen.insert($0.title.trimmingCharacters(in: .whitespaces).lowercased()).inserted }
                .map { VoiceOption(id: "\($0.title)#\($0.id)", name: $0.title, detail: $0.detail, group: "Popular on Fish Audio") }
            return mine + popular
        case .elevenLabs:
            guard let key = engine.apiKey else { return [] }
            var request = URLRequest(url: URL(string: "https://api.elevenlabs.io/v2/voices?page_size=100")!)
            request.timeoutInterval = 15
            request.setValue(key, forHTTPHeaderField: "xi-api-key")
            guard let data = try? await HTTP.send(request),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
            return (obj["voices"] as? [[String: Any]] ?? []).compactMap { v in
                guard let id = v["voice_id"] as? String, let name = v["name"] as? String else { return nil }
                let labels = (v["labels"] as? [String: String] ?? [:])
                let detail = ["gender", "age", "accent", "descriptive", "use_case"].compactMap { labels[$0] }.joined(separator: " · ")
                let mine = (v["category"] as? String).map { ["cloned", "generated", "professional"].contains($0) } ?? false
                return VoiceOption(id: "\(name)#\(id)", name: name, detail: detail, group: mine ? "Your voices" : "ElevenLabs voices")
            }.sorted { ($0.group == "Your voices" ? 0 : 1, $0.name) < ($1.group == "Your voices" ? 0 : 1, $1.name) }
        case .openAISpeech:
            if engine.isLocal, !(await isRunning()) { return [] }
            if engine.baseURL?.contains("api.openai.com") == true {
                return Self.openAIStyles.map { VoiceOption(id: $0.0, name: $0.0.capitalized, detail: $0.1, group: "OpenAI voices") }
            }
            return await voices(language: language).map { VoiceOption(id: $0, name: $0, group: engine.name) }
        }
    }

    /// `edge-tts --list-voices` table → voices in `language`, grouped by region.
    static func parseEdge(_ table: String, language: String) -> [VoiceOption] {
        let regions = ["US": "United States", "GB": "United Kingdom", "AU": "Australia", "CA": "Canada", "IN": "India",
                       "IE": "Ireland", "NZ": "New Zealand", "ZA": "South Africa", "SG": "Singapore", "PH": "Philippines",
                       "KE": "Kenya", "NG": "Nigeria", "TZ": "Tanzania", "HK": "Hong Kong"]
        // Columns sit at the header's offsets (categories and personalities hold spaces).
        let lines = table.split(separator: "\n").map(String.init)
        guard let header = lines.first(where: { $0.hasPrefix("Name") }) else { return [] }
        func offset(_ word: String) -> Int? { header.range(of: word).map { header.distance(from: header.startIndex, to: $0.lowerBound) } }
        let gender = offset("Gender") ?? 33, categories = offset("ContentCategories") ?? 43, personality = offset("VoicePersonalities") ?? 66
        func column(_ line: String, _ from: Int, _ to: Int?) -> String {
            let chars = Array(line)
            guard from < chars.count else { return "" }
            return String(chars[from..<min(to ?? chars.count, chars.count)]).trimmingCharacters(in: .whitespaces)
        }
        var out: [VoiceOption] = []
        for line in lines {
            let id = column(line, 0, gender)
            guard id.hasPrefix("\(language)-"), id.hasSuffix("Neural") else { continue }
            let parts = id.split(separator: "-")
            guard parts.count >= 3 else { continue }
            let region = String(parts[1])
            let name = String(parts[2...].joined(separator: "-").dropLast("Neural".count))
                .replacingOccurrences(of: "Multilingual", with: " (multilingual)")
            let detail = [column(line, gender, categories), column(line, personality, nil)]
                .filter { !$0.isEmpty }.joined(separator: " · ")
            out.append(VoiceOption(id: id, name: name, detail: detail, group: regions[region] ?? region))
        }
        // US first, then the other regions alphabetically.
        return out.sorted { a, b in
            if (a.group == "United States") != (b.group == "United States") { return a.group == "United States" }
            return (a.group, a.name) < (b.group, b.name)
        }
    }

    /// Google's own one-word description of each Gemini voice.
    public static let geminiStyles: [(String, String)] = [
        ("Zephyr", "Bright"), ("Puck", "Upbeat"), ("Charon", "Informative"), ("Kore", "Firm"), ("Fenrir", "Excitable"),
        ("Leda", "Youthful"), ("Orus", "Firm"), ("Aoede", "Breezy"), ("Callirrhoe", "Easy-going"), ("Autonoe", "Bright"),
        ("Enceladus", "Breathy"), ("Iapetus", "Clear"), ("Umbriel", "Easy-going"), ("Algieba", "Smooth"),
        ("Despina", "Smooth"), ("Erinome", "Clear"), ("Algenib", "Gravelly"), ("Rasalgethi", "Informative"),
        ("Laomedeia", "Upbeat"), ("Achernar", "Soft"), ("Alnilam", "Firm"), ("Schedar", "Even"), ("Gacrux", "Mature"),
        ("Pulcherrima", "Forward"), ("Achird", "Friendly"), ("Zubenelgenubi", "Casual"), ("Vindemiatrix", "Gentle"),
        ("Sadachbia", "Lively"), ("Sadaltager", "Knowledgeable"), ("Sulafat", "Warm"),
    ]

    static let openAIStyles: [(String, String)] = [
        ("alloy", "Neutral"), ("ash", "Clear, male"), ("ballad", "Warm, expressive"), ("coral", "Warm, female"),
        ("echo", "Calm, male"), ("fable", "Storyteller, British"), ("nova", "Bright, female"), ("onyx", "Deep, male"),
        ("sage", "Soft, female"), ("shimmer", "Gentle, female"), ("verse", "Expressive"),
    ]
}

extension FishAudioTTS {
    public struct PublicVoice: Sendable { public let id: String; public let title: String; public let detail: String }

    /// The most used public voices in a language (Fish's own voice library).
    public func popularVoices(language: String = "en", count: Int = 100) async throws -> [PublicVoice] {
        var c = URLComponents(string: "https://api.fish.audio/model")!
        c.queryItems = [.init(name: "page_size", value: String(count)), .init(name: "sort_by", value: "task_count"),
                        .init(name: "language", value: language)]
        var request = URLRequest(url: c.url!)
        request.timeoutInterval = 15
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: request)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (obj?["items"] as? [[String: Any]] ?? []).compactMap {
            guard let id = $0["_id"] as? String, let title = $0["title"] as? String else { return nil }
            let tags = $0["tags"] as? [String] ?? []
            // Narration voices only: no character impressions or sound effects.
            guard tags.contains(where: { ["narration", "storytelling", "narrative"].contains($0) }),
                  !tags.contains(where: { ["character-voice", "meme", "asmr", "anime", "gaming"].contains($0) }) else { return nil }
            // Leave out what reads as a real person's name ("First Last"): no voice impersonations.
            let words = title.split(separator: " ")
            if words.count == 2, words.allSatisfy({ $0.first?.isUppercase == true && $0.dropFirst().allSatisfy(\.isLowercase) }) { return nil }
            return PublicVoice(id: id, title: title.trimmingCharacters(in: .whitespaces), detail: tags.prefix(3).joined(separator: ", "))
        }
    }
}

extension SpeechSynthesizer {
    /// For a server on this Mac: is it answering?
    public func isRunning() async -> Bool {
        guard let base = engine.baseURL.flatMap(URL.init(string:)) else { return false }
        var request = URLRequest(url: base.appendingPathComponent("models"))
        request.timeoutInterval = 2
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
        return (response as? HTTPURLResponse) != nil
    }
}
