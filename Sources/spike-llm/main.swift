// Spike 4: can each provider fill a template's parameters as valid JSON?
// Validate, repair once with the errors, then render the result.
//
// Endpoints come from environment variables (any subset):
//   CLIPFORGE_ANTHROPIC_KEY  [CLIPFORGE_ANTHROPIC_MODEL, default claude-sonnet-5-5]
//   CLIPFORGE_OPENAI_KEY     CLIPFORGE_OPENAI_MODEL
//   CLIPFORGE_NVIDIA_KEY     CLIPFORGE_NVIDIA_MODEL   (https://integrate.api.nvidia.com/v1)
//   CLIPFORGE_LOCAL_MODEL    [CLIPFORGE_LOCAL_URL, default http://localhost:11434/v1 (Ollama)]
// With none set, runs an offline self-test of the validate → repair → render path.
import ClipForgeCore
import Foundation

let env = ProcessInfo.processInfo.environment

var endpoints: [ModelEndpoint] = []
if let key = env["CLIPFORGE_ANTHROPIC_KEY"] {
    endpoints.append(.init(name: "Anthropic", kind: .anthropic, baseURL: URL(string: "https://api.anthropic.com")!,
                           apiKey: key, model: env["CLIPFORGE_ANTHROPIC_MODEL"] ?? "claude-sonnet-5-5"))
}
if let key = env["CLIPFORGE_OPENAI_KEY"], let model = env["CLIPFORGE_OPENAI_MODEL"] {
    endpoints.append(.init(name: "OpenAI", kind: .openAICompatible, baseURL: URL(string: "https://api.openai.com/v1")!,
                           apiKey: key, model: model))
}
if let key = env["CLIPFORGE_NVIDIA_KEY"], let model = env["CLIPFORGE_NVIDIA_MODEL"] {
    endpoints.append(.init(name: "NVIDIA", kind: .openAICompatible,
                           baseURL: URL(string: "https://integrate.api.nvidia.com/v1")!, apiKey: key, model: model))
}
if let model = env["CLIPFORGE_LOCAL_MODEL"] {
    endpoints.append(.init(name: "Local", kind: .openAICompatible,
                           baseURL: URL(string: env["CLIPFORGE_LOCAL_URL"] ?? "http://localhost:11434/v1")!,
                           apiKey: nil, model: model))
}

// The scene-planning prompt, carrying the reference skills' rules.
let system = """
You plan one animated diagram scene for an explainer video. Return ONLY a JSON object, no prose:
{"title": string, "nodes": [string, ...], "background": "#RRGGBB", "ink": "#RRGGBB", "accent": "#RRGGBB", "muted": "#RRGGBB"}
Rules:
- title: the one idea of the scene, 3-48 characters, plain words, no step numbers.
- nodes: 3-5 stages of the mechanism in order, each 1-18 characters, at most 3 words.
- Colours come from the subject, not a tech template: no dark navy or black ground with a neon or purple accent.
- ink must be readable on background (contrast ratio at least 4.5:1); muted is a quieter line colour.
"""

let briefs = [
    "How a card payment gets approved in under two seconds",
    "How rain becomes the water in your kitchen tap",
    "How a podcast episode travels from the microphone to your phone",
]

func luminance(_ hex: String) -> Double? {
    guard hex.count == 7, hex.hasPrefix("#"), let v = Int(hex.dropFirst(), radix: 16) else { return nil }
    func ch(_ c: Int) -> Double { let s = Double(c) / 255; return s <= 0.03928 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4) }
    return 0.2126 * ch(v >> 16 & 255) + 0.7152 * ch(v >> 8 & 255) + 0.0722 * ch(v & 255)
}

/// Returns the params, or the list of problems.
func validate(_ text: String) -> Result<[String: Any], ValidationErrors> {
    guard let json = extractJSONObject(text), let data = json.data(using: .utf8),
          let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
        return .failure(ValidationErrors(list: ["response is not a JSON object"]))
    }
    var errors: [String] = []
    if let t = obj["title"] as? String { if !(3...48).contains(t.count) { errors.append("title must be 3-48 characters (got \(t.count))") } }
    else { errors.append("title missing or not a string") }
    if let nodes = obj["nodes"] as? [String] {
        if !(3...5).contains(nodes.count) { errors.append("nodes must have 3-5 items (got \(nodes.count))") }
        for n in nodes where !(1...18).contains(n.count) { errors.append("node \"\(n)\" must be 1-18 characters") }
    } else { errors.append("nodes missing or not an array of strings") }
    for key in ["background", "ink", "accent", "muted"] {
        if luminance(obj[key] as? String ?? "") == nil { errors.append("\(key) must be a #RRGGBB colour") }
    }
    if let bg = luminance(obj["background"] as? String ?? ""), let ink = luminance(obj["ink"] as? String ?? "") {
        let ratio = (max(bg, ink) + 0.05) / (min(bg, ink) + 0.05)
        if ratio < 4.5 { errors.append(String(format: "ink/background contrast is %.1f:1, needs 4.5:1", ratio)) }
    }
    return errors.isEmpty ? .success(obj) : .failure(ValidationErrors(list: errors))
}

struct ValidationErrors: Error { let list: [String] }

@MainActor
func renderStill(_ params: [String: Any], name: String, renderer: TemplateRenderer) async throws -> URL {
    let duration = try await renderer.load(template: Spike.template("diagram-reveal"), root: Spike.templates,
                                           params: params, transparent: false)
    let url = Spike.out.appendingPathComponent("llm-\(name).png")
    Spike.writePNG(try await renderer.frame(at: duration - 0.5), to: url)
    return url
}

Spike.run {
    let renderer = TemplateRenderer(format: .landscape1080)

    guard !endpoints.isEmpty else {
        Spike.log("No model endpoints configured; running the offline self-test.")
        let canned = [
            ("prose-wrapped", "Sure! Here it is:\n```json\n{\"title\":\"Rain to tap\",\"nodes\":[\"Rain\",\"Reservoir\",\"Treatment\",\"Your tap\"],\"background\":\"#EEF3F1\",\"ink\":\"#14302A\",\"accent\":\"#2F7D6B\",\"muted\":\"#8CA39C\"}\n```"),
            ("too-many-nodes", "{\"title\":\"Payments\",\"nodes\":[\"a\",\"b\",\"c\",\"d\",\"e\",\"f\"],\"background\":\"#FFFFFF\",\"ink\":\"#000000\",\"accent\":\"#D2452C\",\"muted\":\"#999999\"}"),
            ("low-contrast", "{\"title\":\"Podcast path\",\"nodes\":[\"Mic\",\"Edit\",\"Host\"],\"background\":\"#0B1026\",\"ink\":\"#1B2A5A\",\"accent\":\"#7C4DFF\",\"muted\":\"#333333\"}"),
            ("not-json", "I can't help with that."),
        ]
        for (name, text) in canned {
            switch validate(text) {
            case .success(let params):
                let url = try await renderStill(params, name: "selftest-\(name)", renderer: renderer)
                Spike.log("✓ \(name): valid → rendered \(url.lastPathComponent)")
            case .failure(let e):
                Spike.log("✗ \(name): \(e.list.joined(separator: "; "))")
            }
        }
        return
    }

    for endpoint in endpoints {
        let client = ModelClient(endpoint)
        var firstTry = 0, afterRepair = 0, latencies: [Double] = []
        for (i, brief) in briefs.enumerated() {
            var messages = [ChatMessage(.user, "Scene brief: \(brief)")]
            for attempt in 0..<2 {
                let t0 = Date()
                let reply: String
                do { reply = try await client.complete(system: system, messages: messages) }
                catch { Spike.log("\(endpoint) brief \(i + 1): request failed: \(error)"); break }
                latencies.append(Date().timeIntervalSince(t0))
                switch validate(reply) {
                case .success(let params):
                    if attempt == 0 { firstTry += 1 } else { afterRepair += 1 }
                    let url = try await renderStill(params, name: "\(endpoint.name.lowercased())-\(i + 1)", renderer: renderer)
                    Spike.log("\(endpoint) brief \(i + 1): valid on attempt \(attempt + 1) → \(url.lastPathComponent)")
                case .failure(let e):
                    Spike.log("\(endpoint) brief \(i + 1) attempt \(attempt + 1): \(e.list.joined(separator: "; "))")
                    messages += [ChatMessage(.assistant, reply),
                                 ChatMessage(.user, "That failed validation: \(e.list.joined(separator: "; ")). Return the corrected JSON object only.")]
                    continue
                }
                break
            }
        }
        let avg = latencies.isEmpty ? 0 : latencies.reduce(0, +) / Double(latencies.count)
        Spike.log(String(format: "== %@: %d/%d valid first try, %d more after one repair, mean latency %.1f s",
                         endpoint.description, firstTry, briefs.count, afterRepair, avg))
    }
}
