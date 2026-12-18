import Foundation

/// One configured model. Two wire formats cover every provider in the plan:
/// Anthropic's Messages API, and OpenAI-compatible chat completions (OpenAI,
/// NVIDIA NIM, Ollama, LM Studio, MLX server).
public struct ModelEndpoint: Sendable, CustomStringConvertible {
    public enum Kind: Sendable, Equatable { case anthropic, openAICompatible, agent(AgentCLI) }
    public var name: String
    public var kind: Kind
    public var baseURL: URL
    public var apiKey: String?
    public var model: String
    public var thinkingOff: Bool

    public init(name: String, kind: Kind, baseURL: URL, apiKey: String?, model: String, thinkingOff: Bool = false) {
        self.name = name; self.kind = kind; self.baseURL = baseURL; self.apiKey = apiKey; self.model = model
        self.thinkingOff = thinkingOff
    }

    public var description: String { "\(name) (\(model))" }
}

public enum ModelError: Error, CustomStringConvertible {
    case http(Int, String)
    case shape(String)
    public var description: String {
        switch self {
        case .http(let code, let body): "HTTP \(code): \(body.prefix(300))"
        case .shape(let s): "unexpected response: \(s.prefix(300))"
        }
    }
}

public struct ChatMessage: Sendable {
    public enum Role: String, Sendable { case user, assistant }
    public struct Image: Sendable {
        public var data: Data
        public var mediaType: String   // image/jpeg or image/png
        public init(data: Data, mediaType: String = "image/jpeg") { self.data = data; self.mediaType = mediaType }
    }
    public var role: Role
    public var content: String
    /// Images sent with the text, for vision models.
    public var images: [Image]
    public init(_ role: Role, _ content: String, images: [Image] = []) {
        self.role = role; self.content = content; self.images = images
    }

    /// The message in each wire format; plain string content when there are no images.
    func wire(_ kind: ModelEndpoint.Kind) -> [String: Any] {
        guard !images.isEmpty else { return ["role": role.rawValue, "content": content] }
        let parts: [[String: Any]] = images.map { image in
            let b64 = image.data.base64EncodedString()
            switch kind {
            case .anthropic:
                return ["type": "image", "source": ["type": "base64", "media_type": image.mediaType, "data": b64]]
            case .openAICompatible, .agent:
                return ["type": "image_url", "image_url": ["url": "data:\(image.mediaType);base64,\(b64)"]]
            }
        }
        return ["role": role.rawValue, "content": parts + [["type": "text", "text": content]]]
    }
}

/// Minimal client: one request, text out. No SDKs, no streaming.
public struct ModelClient: Sendable {
    public let endpoint: ModelEndpoint
    /// Ask OpenAI-compatible servers for JSON mode. Some providers reject it
    /// with images; callers can turn it off and rely on extractJSONObject.
    public var jsonMode = true
    /// What the call is for, in the video's AI usage breakdown.
    public var step = "Other"
    /// How long to wait for a reply (a whole Studio look takes far longer than a script).
    public var timeout: Double = 180
    public init(_ endpoint: ModelEndpoint, step: String = "Other", timeout: Double = 180) {
        self.endpoint = endpoint; self.step = step; self.timeout = timeout
    }

    /// A model a provider offers, and whether it takes images.
    public struct Offered: Sendable, Hashable {
        public var id: String
        public var vision: Bool
        /// True when the provider said so; false when guessed from the name.
        public var visionKnown: Bool
    }

    /// The models this provider offers for chat, from its `/models` list
    /// (embedding, reranking, safety and speech models left out). Vision comes
    /// from the provider's own data where it gives it (OpenRouter, Ollama,
    /// Anthropic and Gemini models all take images), else from the name.
    public func availableModels() async throws -> [Offered] {
        if case .agent(let agent) = endpoint.kind { return await agent.models() }
        var request: URLRequest
        switch endpoint.kind {
        case .agent: return []
        case .anthropic:
            request = URLRequest(url: URL(string: endpoint.baseURL.appendingPathComponent("v1/models").absoluteString + "?limit=1000")!)
            request.setValue(endpoint.apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        case .openAICompatible:
            request = URLRequest(url: endpoint.baseURL.appendingPathComponent("models"))
            if let key = endpoint.apiKey { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        }
        request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw ModelError.http(status, String(decoding: data.prefix(300), as: UTF8.self)) }
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let list = (obj?["data"] as? [[String: Any]]) ?? (obj?["models"] as? [[String: Any]]) ?? []
        let host = endpoint.baseURL.host ?? ""
        let allVision = endpoint.kind == .anthropic || host.contains("googleapis")
        var out: [String: Offered] = [:]
        for m in list {
            guard var id = (m["id"] as? String) ?? (m["name"] as? String) else { continue }
            if id.hasPrefix("models/") { id = String(id.dropFirst(7)) }
            guard Self.isChatModel(id) else { continue }
            // OpenRouter: architecture.input_modalities; some servers: capabilities / modalities.
            let arch = m["architecture"] as? [String: Any]
            let inputs = (arch?["input_modalities"] as? [String]) ?? (m["input_modalities"] as? [String])
                ?? (m["modalities"] as? [String]) ?? (m["capabilities"] as? [String])
            if let inputs {
                out[id] = Offered(id: id, vision: inputs.contains { $0 == "image" || $0 == "vision" }, visionKnown: true)
            } else if allVision {
                out[id] = Offered(id: id, vision: !id.contains("embedding") && !id.contains("aqa"), visionKnown: true)
            } else {
                out[id] = Offered(id: id, vision: Self.looksVisual(id), visionKnown: false)
            }
        }
        // Providers that don't say (NVIDIA, local servers): look the model up in
        // OpenRouter's public catalog, which lists what each model takes in.
        if out.values.contains(where: { !$0.visionKnown }), let catalog = await Self.publicCatalog() {
            for (id, m) in out where !m.visionKnown {
                if let v = catalog[Self.catalogKey(id)] { out[id] = Offered(id: id, vision: v, visionKnown: true) }
            }
        }
        return out.values.sorted { $0.id.localizedCaseInsensitiveCompare($1.id) == .orderedAscending }
    }

    /// "nvidia/Nemotron-3.5-Super-VL:free" → "nemotron-3.5-super-vl".
    static func catalogKey(_ id: String) -> String {
        var s = id.lowercased()
        if let slash = s.lastIndex(of: "/") { s = String(s[s.index(after: slash)...]) }
        if let colon = s.firstIndex(of: ":") { s = String(s[..<colon]) }
        for suffix in ["-preview", "-instruct", "-it", "-latest"] where s.hasSuffix(suffix) { s = String(s.dropLast(suffix.count)) }
        return s
    }

    /// Model name → takes images, from OpenRouter's public model list (no key needed). Fetched once.
    static func publicCatalog() async -> [String: Bool]? {
        if let cached = await CatalogCache.shared.value { return cached }
        guard let url = URL(string: "https://openrouter.ai/api/v1/models") else { return nil }
        var request = URLRequest(url: url); request.timeoutInterval = 20
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["data"] as? [[String: Any]] else { return nil }
        var map: [String: Bool] = [:]
        for m in list {
            guard let id = m["id"] as? String,
                  let inputs = (m["architecture"] as? [String: Any])?["input_modalities"] as? [String] else { continue }
            let key = catalogKey(id)
            map[key] = (map[key] ?? false) || inputs.contains("image")
        }
        await CatalogCache.shared.set(map)
        return map
    }

    actor CatalogCache {
        static let shared = CatalogCache()
        var value: [String: Bool]?
        func set(_ v: [String: Bool]) { value = v }
    }

    static func isChatModel(_ id: String) -> Bool {
        let s = id.lowercased()
        let skip = ["embed", "rerank", "retriever", "guard", "safety", "reward", "tts", "asr", "whisper", "parakeet",
                    "canary", "riva", "clip", "parse", "ocdr", "nv-yolox", "paddle", "dall-e", "image-gen", "moderation",
                    "transcribe", "audio", "speech", "sdxl", "stable-diffusion", "flux", "cosmos-predict", "detector",
                    "-live", "live-", "lyria", "genie", "nano-banana", "imagen", "veo-", "robotics", "translate", "gliner",
                    "starcoder", "calibration", "pii"]
        return !skip.contains { s.contains($0) }
    }

    /// A guess from the name: does this model take images?
    public static func looksVisual(_ id: String) -> Bool {
        let s = id.lowercased()
        if s.range(of: #"(^|[-_/.:])vl([-_/.:0-9]|$)"#, options: .regularExpression) != nil { return true }
        return ["vision", "vlm", "llava", "llama-4", "llama4", "gemma-3", "gemma3", "gemma-4", "pixtral", "gemini", "claude",
                "gpt-4o", "gpt-4.1", "gpt-5", "o3", "o4", "multimodal", "kimi-k2.5", "omni", "minicpm-v", "moondream",
                "internvl", "glm-4.5v", "glm-4.6v", "nemotron-nano-12b-v2-vl", "mistral-small-3", "mistral-medium-3"]
            .contains { s.contains($0) }
    }

    public func complete(system: String, messages: [ChatMessage], maxTokens: Int = 1500,
                         json: Bool = true) async throws -> String {
        let t0 = Date()
        do {
            let text: String, usage: (Int, Int)
            do { (text, usage) = try await call(system: system, messages: messages, maxTokens: maxTokens, json: json) }
            catch ModelError.shape(let why) where why.contains("whole reply on reasoning") {
                // Some reasoning models ignore "thinking off": give the thinking room
                // and ask for less of it, once.
                (text, usage) = try await call(system: system, messages: messages, maxTokens: max(maxTokens * 4, 12_000),
                                               json: json, lowEffort: true)
            }
            UsageLog.record(.init(step: step, model: endpoint.model, inputTokens: usage.0, outputTokens: usage.1,
                                  seconds: Date().timeIntervalSince(t0), ok: true))
            return text
        } catch {
            UsageLog.record(.init(step: step, model: endpoint.model, seconds: Date().timeIntervalSince(t0), ok: false))
            throw error
        }
    }

    private func call(system: String, messages: [ChatMessage], maxTokens: Int,
                      json: Bool, lowEffort: Bool = false) async throws -> (String, (Int, Int)) {
        if case .agent(let agent) = endpoint.kind {
            // A signed-in app takes plain text; pictures can't be passed through.
            let prompt = messages.map { ($0.role == .assistant ? "Assistant: " : "") + $0.content }.joined(separator: "\n\n")
            let suffix = json ? "\n\nReply with the JSON only, no prose and no code fences." : ""
            return try await agent.complete(system: system, prompt: prompt + suffix, model: endpoint.model)
        }
        var request: URLRequest
        var body: [String: Any]
        let msgs = messages.map { $0.wire(endpoint.kind) }
        switch endpoint.kind {
        case .anthropic:
            request = URLRequest(url: endpoint.baseURL.appendingPathComponent("v1/messages"))
            request.setValue(endpoint.apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            body = ["model": endpoint.model, "max_tokens": maxTokens, "system": system, "messages": msgs]
        case .openAICompatible:
            request = URLRequest(url: endpoint.baseURL.appendingPathComponent("chat/completions"))
            if let key = endpoint.apiKey { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
            body = ["model": endpoint.model, "max_tokens": maxTokens, "temperature": 0.4,
                    "messages": [["role": "system", "content": system]] + msgs]
            if json, jsonMode { body["response_format"] = ["type": "json_object"] }
            if endpoint.thinkingOff { body["chat_template_kwargs"] = ["enable_thinking": false] }
            if lowEffort { body["reasoning_effort"] = "low" }
        case .agent: fatalError("handled above")
        }
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        if endpoint.baseURL.host?.contains("openrouter") == true {
            request.setValue("ClipForge", forHTTPHeaderField: "X-Title")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let text = String(decoding: data, as: UTF8.self)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw ModelError.http(status, text) }
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let u = obj?["usage"] as? [String: Any]
        let usage = ((u?["input_tokens"] ?? u?["prompt_tokens"]) as? Int ?? 0,
                     (u?["output_tokens"] ?? u?["completion_tokens"]) as? Int ?? 0)
        switch endpoint.kind {
        case .anthropic:
            let blocks = obj?["content"] as? [[String: Any]] ?? []
            let out = blocks.compactMap { $0["text"] as? String }.joined()
            guard !out.isEmpty else { throw ModelError.shape(text) }
            return (out, usage)
        case .openAICompatible:
            guard let choices = obj?["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any] else { throw ModelError.shape(text) }
            guard let out = message["content"] as? String, !out.isEmpty else {
                // Reasoning models can spend the whole budget thinking.
                if (message["reasoning_content"] as? String)?.isEmpty == false || (message["reasoning"] as? String)?.isEmpty == false {
                    throw ModelError.shape("\(endpoint.name) used its whole reply on reasoning and gave no answer (finish: \(choices.first?["finish_reason"] ?? "?")). Turn its thinking off in Settings → Models, or allow longer replies.")
                }
                throw ModelError.shape(text)
            }
            return (out, usage)
        case .agent: return ("", usage)
        }
    }
}

/// Pulls the first JSON object out of model text (models often wrap it in prose or fences).
public func extractJSONObject(_ text: String) -> String? {
    guard let start = text.firstIndex(of: "{") else { return nil }
    var depth = 0, inString = false, escaped = false
    for i in text[start...].indices {
        let c = text[i]
        if inString {
            if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }
            continue
        }
        if c == "\"" { inString = true }
        else if c == "{" { depth += 1 }
        else if c == "}" { depth -= 1; if depth == 0 { return String(text[start...i]) } }
    }
    return nil
}
