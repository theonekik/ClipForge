import Foundation

/// One configured model. Two wire formats cover every provider in the plan:
/// Anthropic's Messages API, and OpenAI-compatible chat completions (OpenAI,
/// NVIDIA NIM, Ollama, LM Studio, MLX server).
public struct ModelEndpoint: Sendable, CustomStringConvertible {
    public enum Kind: Sendable { case anthropic, openAICompatible }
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
            case .openAICompatible:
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
    public init(_ endpoint: ModelEndpoint) { self.endpoint = endpoint }

    public func complete(system: String, messages: [ChatMessage], maxTokens: Int = 1500,
                         json: Bool = true) async throws -> String {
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
        }
        request.httpMethod = "POST"
        request.timeoutInterval = 180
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
        switch endpoint.kind {
        case .anthropic:
            let blocks = obj?["content"] as? [[String: Any]] ?? []
            let out = blocks.compactMap { $0["text"] as? String }.joined()
            guard !out.isEmpty else { throw ModelError.shape(text) }
            return out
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
            return out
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
