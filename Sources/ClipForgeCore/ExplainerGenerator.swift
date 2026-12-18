import Foundation

/// Idea → explainer project, following a skill. Two steps, so each can use a
/// different model: the writing model drafts the narration as beats, then the
/// planning model picks a template for each beat and fills its fields. Every
/// reply is validated against the template manifests, with one repair round.
public struct ExplainerGenerator: Sendable {
    public struct Request: Sendable {
        public var skill: Skill
        public var idea: String
        /// A finished script to use instead of writing one.
        public var script: String?
        public var targetSeconds: Int
        public var aspect: AspectPreset
        public var voice: VoiceChoice
        public init(skill: Skill, idea: String, script: String? = nil, targetSeconds: Int = 60,
                    aspect: AspectPreset, voice: VoiceChoice) {
            self.skill = skill; self.idea = idea; self.script = script; self.targetSeconds = targetSeconds
            self.aspect = aspect; self.voice = voice
        }
    }

    public enum Failure: Error, CustomStringConvertible {
        case noModel(String), invalid(String)
        public var description: String {
            switch self {
            case .noModel(let task): "No model is ready for \(task). Choose one in Settings → Models."
            case .invalid(let s): "The model's reply couldn't be used: \(s)"
            }
        }
    }

    public let catalog: TemplateCatalog
    public let writer: ModelProfile?
    public let planner: ModelProfile?

    public init(catalog: TemplateCatalog, settings: AppSettings) {
        self.catalog = catalog
        writer = settings.model(for: .writing)
        planner = settings.model(for: .planning)
    }

    public func generate(_ request: Request, status: @Sendable (String) async -> Void = { _ in }) async throws -> Project {
        guard let planner, planner.isReady, let planEndpoint = planner.endpoint else { throw Failure.noModel("scene planning") }

        // 1. Narration beats.
        let title: String, beats: [String]
        if let script = request.script?.trimmingCharacters(in: .whitespacesAndNewlines), !script.isEmpty {
            await status("Splitting your script into scenes")
            beats = Self.split(script)
            title = String(request.idea.prefix(60)).isEmpty ? "Untitled" : String(request.idea.prefix(60))
        } else {
            guard let writer, writer.isReady, let endpoint = writer.endpoint else { throw Failure.noModel("script writing") }
            await status("Writing the script with \(writer.name)")
            (title, beats) = try await writeBeats(request, client: ModelClient(endpoint, step: "Script writing"))
        }

        // 2. Templates and fields per beat.
        await status("Planning scenes with \(planner.name)")
        let scenes = try await planScenes(request, beats: beats, client: ModelClient(planEndpoint, step: "Scene planning"))

        var project = Project(title: title, kind: .explainer, skill: request.skill.id, aspect: request.aspect,
                              style: request.skill.style ?? .init(), voice: request.voice, scenes: scenes)
        if project.title.isEmpty { project.title = "Untitled" }
        return project
    }

    // MARK: Writing

    private func writeBeats(_ r: Request, client: ModelClient) async throws -> (String, [String]) {
        let words = r.targetSeconds * 140 / 60
        let system = """
        You write narration for short animated explainer videos.
        Skill: \(r.skill.name). \(r.skill.summary)
        Rules:
        \(r.skill.rules.map { "- \($0)" }.joined(separator: "\n"))
        - The whole narration is about \(words) words (\(r.targetSeconds) seconds at 140 words a minute).
        - Split it into beats, one per scene: \(max(3, r.targetSeconds / 9)) to \(max(4, r.targetSeconds / 6)) beats.
        - Plain spoken English. No stage directions, no emoji, no markdown.
        Reply with JSON only: {"title": "short video title", "beats": ["narration for scene 1", "…"]}
        """
        let user = "Make a video about: \(r.idea)"
        var reply = try await client.complete(system: system, messages: [ChatMessage(.user, user)], maxTokens: 2000)
        for attempt in 0..<2 {
            if let json = extractJSONObject(reply), let data = json.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let beats = (obj["beats"] as? [Any])?.compactMap({ $0 as? String }).filter({ !$0.isEmpty }), beats.count >= 2 {
                return (obj["title"] as? String ?? String(r.idea.prefix(60)), beats)
            }
            guard attempt == 0 else { break }
            reply = try await client.complete(system: system, messages: [
                ChatMessage(.user, user), ChatMessage(.assistant, reply),
                ChatMessage(.user, "Reply again with only the JSON object {\"title\": …, \"beats\": [ … ]}."),
            ], maxTokens: 2000)
        }
        throw Failure.invalid("no beats in the script reply")
    }

    /// A pasted script: one scene per paragraph, or per two sentences.
    static func split(_ script: String) -> [String] {
        let paragraphs = script.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if paragraphs.count >= 3 { return paragraphs }
        var sentences: [String] = []
        script.enumerateSubstrings(in: script.startIndex..., options: .bySentences) { s, _, _, _ in
            if let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { sentences.append(s) }
        }
        return stride(from: 0, to: sentences.count, by: 2).map { sentences[$0..<min($0 + 2, sentences.count)].joined(separator: " ") }
    }

    // MARK: Planning

    private func planScenes(_ r: Request, beats: [String], client: ModelClient) async throws -> [VideoScene] {
        let manifests = r.skill.templates.compactMap(catalog.manifest)
        let templateDocs = manifests.map { m in
            let fields = m.fields.map { f in
                let type = switch f.kind {
                case .text, .longText: "string"
                case .lines: "array of strings"
                case .number: "number"
                }
                return "    \"\(f.key)\": \(type) — \(f.label)\(f.help.map { ". \($0)" } ?? "")"
            }.joined(separator: "\n")
            return "- \(m.id): \(m.summary)\n\(fields)"
        }.joined(separator: "\n")
        let numbered = beats.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        let system = """
        You storyboard animated explainer videos. For each narration beat, choose one template and fill its fields.
        Skill: \(r.skill.name).
        Rules:
        \(r.skill.rules.map { "- \($0)" }.joined(separator: "\n"))
        - On-screen text is short and complements the narration; never copy the narration.
        - Use only numbers that appear in the narration or the idea.
        Templates and their fields:
        \(templateDocs)
        Reply with JSON only: {"scenes": [{"template": "id", "params": {…}}, …]} with exactly \(beats.count) scenes, in order.
        """
        let user = "Idea: \(r.idea)\nNarration beats:\n\(numbered)"
        var messages = [ChatMessage(.user, user)]
        var lastErrors: [String] = []
        for attempt in 0..<2 {
            let reply = try await client.complete(system: system, messages: messages, maxTokens: 3000)
            let (scenes, errors) = validate(reply, beats: beats, allowed: manifests)
            if errors.isEmpty, let scenes { return scenes }
            lastErrors = errors
            guard attempt == 0 else { break }
            messages += [ChatMessage(.assistant, reply),
                         ChatMessage(.user, "Fix these problems and reply with the full JSON again: \(errors.joined(separator: "; "))")]
        }
        throw Failure.invalid(lastErrors.prefix(4).joined(separator: "; "))
    }

    func validate(_ reply: String, beats: [String], allowed: [TemplateManifest]) -> ([VideoScene]?, [String]) {
        guard let json = extractJSONObject(reply), let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["scenes"] as? [[String: Any]] else { return (nil, ["no {\"scenes\": […]} object"]) }
        var errors: [String] = []
        if list.count != beats.count { errors.append("expected \(beats.count) scenes, got \(list.count)") }
        var scenes: [VideoScene] = []
        for (i, item) in list.prefix(beats.count).enumerated() {
            guard let id = item["template"] as? String, let m = allowed.first(where: { $0.id == id }) else {
                errors.append("scene \(i + 1): template must be one of \(allowed.map(\.id).joined(separator: ", "))"); continue
            }
            let raw = item["params"] as? [String: Any] ?? [:]
            var params: [String: JSONValue] = [:]
            for f in m.fields {
                guard let v = raw[f.key] else { continue }
                switch f.kind {
                case .text, .longText:
                    if let s = v as? String { params[f.key] = .string(s) }
                    else if let n = v as? NSNumber { params[f.key] = .string(n.stringValue) }
                    else { errors.append("scene \(i + 1): \(f.key) must be a string") }
                case .lines:
                    if let a = v as? [Any] { params[f.key] = .array(a.compactMap { $0 as? String }.map(JSONValue.string)) }
                    else if let s = v as? String { params[f.key] = .array(s.components(separatedBy: "\n").map(JSONValue.string)) }
                    else { errors.append("scene \(i + 1): \(f.key) must be a list of strings") }
                case .number:
                    if let n = v as? NSNumber { params[f.key] = .number(n.doubleValue) }
                    else if let s = v as? String, let n = Double(s.filter { $0.isNumber || $0 == "." }) { params[f.key] = .number(n) }
                    else { errors.append("scene \(i + 1): \(f.key) must be a number") }
                }
            }
            if params.isEmpty { errors.append("scene \(i + 1): no fields filled for \(id)") }
            scenes.append(VideoScene(template: id, params: params, script: beats[i]))
        }
        // A few wrong fields shouldn't sink a whole storyboard: keep defaults for those.
        let fatal = errors.filter { $0.contains("expected") || $0.contains("template must") || $0.contains("no {") }
        return (scenes.count == beats.count ? scenes : nil, fatal.isEmpty && scenes.count == beats.count ? [] : errors)
    }
}
