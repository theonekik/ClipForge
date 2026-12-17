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

    public init(name: String, kind: Kind, baseURL: URL, apiKey: String?, model: String) {
        self.name = name; self.kind = kind; self.baseURL = baseURL; self.apiKey = apiKey; self.model = model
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
    public var role: Role
    public var content: String
    public init(_ role: Role, _ content: String) { self.role = role; self.content = content }
}

/// Minimal client: one request, text out. No SDKs, no streaming.
public struct ModelClient: Sendable {
    public let endpoint: ModelEndpoint
    public init(_ endpoint: ModelEndpoint) { self.endpoint = endpoint }

    public func complete(system: String, messages: [ChatMessage], maxTokens: Int = 1500,
                         json: Bool = true) async throws -> String {
        var request: URLRequest
        var body: [String: Any]
        let msgs = messages.map { ["role": $0.role.rawValue, "content": $0.content] }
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
            if json { body["response_format"] = ["type": "json_object"] }
        }
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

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
                  let message = choices.first?["message"] as? [String: Any],
                  let out = message["content"] as? String else { throw ModelError.shape(text) }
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
