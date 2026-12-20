import Foundation

// MARK: - Speech engines

/// One configured text-to-speech engine. Any engine reachable through one of
/// these wire formats can be added from Settings; keys are in the Keychain.
public struct SpeechEngine: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// macOS `say`. Retired: kept only so old settings still read; never offered.
        case apple
        /// Microsoft Edge's Read Aloud voices through the `edge-tts` tool: free, no key.
        case edge
        /// Google Gemini TTS (Interactions API).
        case gemini
        /// Any OpenAI-style `POST /audio/speech` server: OpenAI, Kokoro-FastAPI,
        /// Voice Studio, LocalAI, Orpheus, Chatterbox and similar.
        case openAISpeech
        /// Fish Audio, including your own cloned voices.
        case fishAudio
        /// ElevenLabs, including your own cloned voices.
        case elevenLabs

        /// The engines that can be added (the Apple voice is no longer offered).
        public static var allCases: [Kind] { [.edge, .gemini, .fishAudio, .elevenLabs, .openAISpeech] }

        public var label: String {
            switch self {
            case .apple: "Apple (on this Mac)"
            case .edge: "Microsoft Edge voices"
            case .gemini: "Google Gemini TTS"
            case .openAISpeech: "OpenAI-compatible speech API"
            case .fishAudio: "Fish Audio"
            case .elevenLabs: "ElevenLabs"
            }
        }

        public var needsKey: Bool { self == .gemini || self == .fishAudio || self == .elevenLabs }
        public var hasBaseURL: Bool { self == .openAISpeech }
        public var hasModel: Bool { self == .gemini || self == .openAISpeech || self == .fishAudio || self == .elevenLabs }
    }

    public var id: String
    public var name: String
    public var kind: Kind
    public var enabled: Bool
    public var baseURL: String?
    public var model: String?
    public var defaultVoice: String?
    /// Environment variable that supplies the key when the Keychain has none.
    public var keyEnv: String?

    public init(id: String, name: String, kind: Kind, enabled: Bool = true, baseURL: String? = nil,
                model: String? = nil, defaultVoice: String? = nil, keyEnv: String? = nil) {
        self.id = id; self.name = name; self.kind = kind; self.enabled = enabled; self.baseURL = baseURL
        self.model = model; self.defaultVoice = defaultVoice; self.keyEnv = keyEnv
    }

    public var keychainAccount: String { "speech.\(id)" }
    public var apiKey: String? { Secrets.value(account: keychainAccount, env: keyEnv) }

    /// A speech server on this Mac (VoiceStudio and the like): it must be open while you narrate.
    public var isLocal: Bool { baseURL.map { $0.contains("127.0.0.1") || $0.contains("localhost") } ?? false }

    /// Usable right now: enabled and, if it needs a key, has one.
    public var isReady: Bool { enabled && (!kind.needsKey || apiKey != nil) }
}

// MARK: - Models

/// One configured language or vision model. Two wire formats cover every
/// provider: Anthropic Messages, and OpenAI-compatible chat completions
/// (OpenAI, NVIDIA NIM, OpenRouter, Gemini, Ollama, LM Studio, llama.cpp, MLX).
public struct ModelProfile: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case anthropic, openAICompatible
        /// A signed-in agent app (Claude Code, Codex, Antigravity): its subscription answers, no key.
        /// `baseURL` is `agent://claude`, `agent://codex` or `agent://antigravity`.
        case agent
        public var label: String {
            switch self {
            case .anthropic: "Anthropic Messages API"
            case .openAICompatible: "OpenAI-compatible API"
            case .agent: "Signed-in app (uses your subscription)"
            }
        }
    }

    public var id: String
    public var name: String
    public var kind: Kind
    public var enabled: Bool
    public var baseURL: String
    public var model: String
    /// Accepts images (frames, screenshots, presenter footage stills).
    public var vision: Bool
    public var keyEnv: String?
    /// Local servers need no key.
    public var needsKey: Bool
    /// Ask a reasoning model to answer directly (`chat_template_kwargs.enable_thinking = false`,
    /// understood by NVIDIA NIM, vLLM and llama.cpp). Nil means: on for Nemotron on NVIDIA.
    public var thinkingOff: Bool?

    public var answersWithoutThinking: Bool {
        thinkingOff ?? (kind == .openAICompatible && baseURL.contains("api.nvidia.com") && model.lowercased().contains("nemotron"))
    }

    public init(id: String, name: String, kind: Kind = .openAICompatible, enabled: Bool = true, baseURL: String,
                model: String, vision: Bool, keyEnv: String? = nil, needsKey: Bool = true) {
        self.id = id; self.name = name; self.kind = kind; self.enabled = enabled; self.baseURL = baseURL
        self.model = model; self.vision = vision; self.keyEnv = keyEnv; self.needsKey = needsKey
    }

    public var keychainAccount: String { "model.\(id)" }
    public var apiKey: String? { Secrets.value(account: keychainAccount, env: keyEnv) }
    /// For a signed-in agent app: which one.
    public var agent: AgentCLI? { kind == .agent ? AgentCLI(rawValue: baseURL.replacingOccurrences(of: "agent://", with: "")) : nil }

    public var isReady: Bool {
        if kind == .agent { return enabled && !model.isEmpty && agent?.isInstalled == true }
        return enabled && !model.isEmpty && (!needsKey || apiKey != nil)
    }

    public var endpoint: ModelEndpoint? {
        guard let url = URL(string: baseURL) else { return nil }
        if let agent { return ModelEndpoint(name: name, kind: .agent(agent), baseURL: url, apiKey: nil, model: model) }
        return ModelEndpoint(name: name, kind: kind == .anthropic ? .anthropic : .openAICompatible,
                             baseURL: url, apiKey: needsKey ? apiKey : nil, model: model, thinkingOff: answersWithoutThinking)
    }
}

/// The creative jobs a model does. Each can use a different model.
public enum ModelTask: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Narration scripts from an idea or outline.
    case writing
    /// Choosing templates and filling their fields as validated JSON.
    case planning
    /// Looking at rendered frames and presenter footage.
    case vision

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .writing: "Script writing"
        case .planning: "Scene planning"
        case .vision: "Vision review"
        }
    }
    public var needsVision: Bool { self == .vision }
}

// MARK: - Settings file

/// App-wide settings, shared by the app and `clipforge-cli`:
/// ~/Library/Application Support/ClipForge/settings.json. No secrets in here.
public struct AppSettings: Codable, Hashable, Sendable {
    public var speechEngines: [SpeechEngine]
    /// Engine ids tried in order when the project's voice fails.
    public var speechFallbacks: [String]
    public var models: [ModelProfile]
    public var taskModels: [String: String]   // ModelTask.rawValue → ModelProfile.id
    /// What every new faceless video starts with (your channel's voice,
    /// look, captions, music and shapes). Optional so older files still load.
    public var channel: ChannelPreset?
    /// Who builds new Studio looks: a model profile id (Claude Code, Antigravity, Codex or an API model).
    /// Nil: Claude Code if it's there, then the others in turn.
    public var studioBuilder: String?
    /// The builder's model, for a signed-in app (nil: the app's own default).
    public var studioBuilderModel: String?
    /// One-time changes to saved defaults already applied (1: new videos default to 1 minute).
    public var defaultsVersion: Int?

    public func engine(_ id: String) -> SpeechEngine? { speechEngines.first { $0.id == id } }
    public func model(_ id: String) -> ModelProfile? { models.first { $0.id == id } }

    public func model(for task: ModelTask) -> ModelProfile? {
        taskModels[task.rawValue].flatMap(model)
    }

    public static var fileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ClipForge/settings.json")
    }

    /// A new Mac: route every task to a signed-in app if there is one (Claude Code first),
    /// so a Claude, ChatGPT or Google plan works with no setup.
    public static var firstRun: AppSettings {
        var s = AppSettings.defaults
        if let agent = ["claude-code", "antigravity", "codex"].first(where: { s.model($0)?.isReady == true }) {
            for t in ModelTask.allCases where t != .vision { s.taskModels[t.rawValue] = agent }
        }
        return s
    }

    public static func load() -> AppSettings {
        guard let data = try? Data(contentsOf: fileURL),
              var s = try? JSONDecoder().decode(AppSettings.self, from: data) else { return .firstRun }
        // Presets added in later versions appear without disturbing edits.
        for e in AppSettings.defaults.speechEngines where s.engine(e.id) == nil { s.speechEngines.append(e) }
        for m in AppSettings.defaults.models where s.model(m.id) == nil { s.models.append(m) }
        // The Apple voice is retired: Edge (free, online) takes its place.
        let apple = Set(s.speechEngines.filter { $0.kind == .apple }.map(\.id))
        s.speechEngines.removeAll { $0.kind == .apple }
        s.speechFallbacks.removeAll { apple.contains($0) }
        if s.speechFallbacks.isEmpty { s.speechFallbacks = ["edge"] }
        // Kiran, 2026-12-18: new videos start at 1 minute, not the old 9-minute default.
        if (s.defaultsVersion ?? 0) < 1 {
            if s.channel?.minutes == 9 { s.channel?.minutes = 1 }
            s.defaultsVersion = 1
        }
        // Testing: CLIPFORGE_STUDIO_BUILDER=antigravity[@model] picks who builds styles.
        if let b = ProcessInfo.processInfo.environment["CLIPFORGE_STUDIO_BUILDER"] {
            let parts = b.split(separator: "@", maxSplits: 1).map(String.init)
            s.studioBuilder = parts[0]; s.studioBuilderModel = parts.count > 1 ? parts[1] : nil
        }
        // Testing: route every task to one provider (CLIPFORGE_ALL_TASKS=claude-code).
        if let all = ProcessInfo.processInfo.environment["CLIPFORGE_ALL_TASKS"], s.model(all) != nil {
            for t in ModelTask.allCases { s.taskModels[t.rawValue] = all }
        }
        return s
    }

    public func save() throws {
        try FileManager.default.createDirectory(at: Self.fileURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(self).write(to: Self.fileURL, options: .atomic)
    }

    public static let defaults = AppSettings(
        speechEngines: [
            SpeechEngine(id: "edge", name: "Edge", kind: .edge, defaultVoice: "en-US-AndrewMultilingualNeural"),
            SpeechEngine(id: "gemini", name: "Gemini", kind: .gemini, model: "gemini-3.8-flash-tts",
                         defaultVoice: "Kore", keyEnv: "GEMINI_API_KEY"),
            SpeechEngine(id: "fish", name: "Fish Audio", kind: .fishAudio, model: "s3-pro",
                         keyEnv: "FISH_API_KEY"),
            SpeechEngine(id: "elevenlabs", name: "ElevenLabs", kind: .elevenLabs, model: "eleven_multilingual_v2",
                         keyEnv: "ELEVENLABS_API_KEY"),
            SpeechEngine(id: "openai", name: "OpenAI", kind: .openAISpeech, enabled: false,
                         baseURL: "https://api.openai.com/v1", model: "gpt-4o-mini-tts",
                         defaultVoice: "alloy", keyEnv: "OPENAI_API_KEY"),
            SpeechEngine(id: "voicestudio", name: "Voice Studio (local)", kind: .openAISpeech, enabled: false,
                         baseURL: "http://127.0.0.1:3900/v1", model: "tts-1"),
        ],
        speechFallbacks: ["edge", "gemini"],
        models: [
            ModelProfile(id: "local-qwen-vl", name: "Qwen2.5-VL 7B (llama.cpp, local)",
                         baseURL: "http://127.0.0.1:8080/v1", model: "ggml-org/Qwen2.5-VL-7B-Instruct-GGUF",
                         vision: true, needsKey: false),
            ModelProfile(id: "ollama", name: "Ollama (local)", enabled: false,
                         baseURL: "http://127.0.0.1:11434/v1", model: "qwen2.5vl:7b", vision: true, needsKey: false),
            ModelProfile(id: "lmstudio", name: "LM Studio (local)", enabled: false,
                         baseURL: "http://127.0.0.1:1234/v1", model: "", vision: true, needsKey: false),
            ModelProfile(id: "nvidia-nemotron-vl", name: "Nemotron 3.5 Super VL (NVIDIA)",
                         baseURL: "https://integrate.api.nvidia.com/v1",
                         model: "nvidia/nemotron-3.5-super-vl-120b-a12b", vision: true, keyEnv: "NVIDIA_API_KEY"),
            ModelProfile(id: "openrouter-nemotron-vl", name: "Nemotron 3.5 Super VL (OpenRouter, free)",
                         baseURL: "https://openrouter.ai/api/v1", model: "nvidia/nemotron-3.5-super-vl:free",
                         vision: true, keyEnv: "OPENROUTER_API_KEY"),
            ModelProfile(id: "gemini", name: "Gemini Flash", baseURL: "https://generativelanguage.googleapis.com/v1beta/openai",
                         model: "gemini-3.8-flash", vision: true, keyEnv: "GEMINI_API_KEY"),
            ModelProfile(id: "claude", name: "Claude Sonnet", kind: .anthropic, baseURL: "https://api.anthropic.com",
                         model: "claude-sonnet-5-5", vision: true, keyEnv: "ANTHROPIC_API_KEY"),
            ModelProfile(id: "openai", name: "OpenAI", enabled: false, baseURL: "https://api.openai.com/v1",
                         model: "", vision: true, keyEnv: "OPENAI_API_KEY"),
            // Signed-in apps: your Claude, ChatGPT or Google plan answers, no API key.
            ModelProfile(id: "claude-code", name: "Claude Code", kind: .agent, baseURL: "agent://claude",
                         model: "sonnet", vision: false, needsKey: false),
            ModelProfile(id: "codex", name: "Codex", kind: .agent, baseURL: "agent://codex",
                         model: "gpt-6-luna", vision: false, needsKey: false),
            ModelProfile(id: "antigravity", name: "Antigravity", kind: .agent, baseURL: "agent://antigravity",
                         model: "gemini-4-hydrogen-low", vision: false, needsKey: false),
        ],
        taskModels: ["writing": "local-qwen-vl", "planning": "local-qwen-vl", "vision": "local-qwen-vl"]
    )
}


/// A channel's defaults for new faceless videos.
public struct ChannelPreset: Codable, Hashable, Sendable {
    public var name: String = "My channel"
    public var voice: VoiceChoice?
    public var look: String = LookCatalog.defaultLookID
    public var captions: CaptionSettings.Style = .pop
    /// A music bed mood ("warm", "curious", …), "look" for the look's own, or "none".
    public var music: String = "look"
    public var formats: [AspectPreset] = [.landscape16x9, .portrait9x16]
    /// Usual length of a long video, in minutes.
    public var minutes: Double = 1
    public var audience: String = ""
    public init() {}
}
