import Foundation

/// Idea → narration script for a faceless video, with `## Chapter` headings,
/// a hook in the first lines, and roughly the asked length (≈150 words a
/// minute). Uses the writing model; long scripts are written chapter by
/// chapter from an outline so a small model keeps its quality.
public struct ScriptWriter: Sendable {
    public struct Request: Sendable {
        public var idea: String
        public var minutes: Double
        public var audience: String
        public var lookName: String
        public init(idea: String, minutes: Double, audience: String = "", lookName: String = "") {
            self.idea = idea; self.minutes = minutes; self.audience = audience; self.lookName = lookName
        }
    }

    public let profile: ModelProfile?
    public init(settings: AppSettings) { profile = settings.model(for: .writing) ?? settings.model(for: .planning) }
    /// Writes with a chosen model (the shoot-out's winner).
    public init(profile: ModelProfile?) { self.profile = profile }

    public static let wordsPerMinute = 150.0

    public func write(_ r: Request, outline given: Outline? = nil, hook: String? = nil,
                      status: @Sendable (String) async -> Void = { _ in }) async throws -> (title: String, script: String) {
        guard let profile, profile.isReady, let endpoint = profile.endpoint else {
            throw ExplainerGenerator.Failure.noModel("script writing")
        }
        let client = ModelClient(endpoint, step: "Script writing")
        let words = Int(r.minutes * Self.wordsPerMinute)
        let style = """
        You write narration for faceless YouTube videos\(r.lookName.isEmpty ? "" : " illustrated in the style \"\(r.lookName)\"").
        Rules: spoken English, short sentences, concrete examples and numbers, one idea per paragraph, no stage directions, \
        no emojis, no "in this video". Open with a hook in the first two sentences: the most surprising fact or a sharp question. \
        Keep a curiosity gap open until the end. End with one memorable line, not a sales pitch.\(r.audience.isEmpty ? "" : " Audience: \(r.audience).")
        """
        // Short videos: one pass.
        if r.minutes <= 2.5 {
            if let given, let hook {
                await status("Writing the script")
                let reply = try await client.complete(system: style, messages: [ChatMessage(.user, """
                Write a \(words)-word narration titled "\(given.title)" about: \(r.idea)
                It must open with exactly this hook: \(hook)
                Narration only, in plain paragraphs.
                """)], maxTokens: words * 3 + 400)
                return (given.title, Self.clean(reply))
            }
            await status("Writing the script")
            let reply = try await client.complete(system: style, messages: [ChatMessage(.user, """
            Write a \(words)-word narration about: \(r.idea)
            First line: TITLE: <a click-worthy title under 60 characters>. Then the narration in plain paragraphs.
            """)], maxTokens: words * 3 + 400)
            return Self.split(reply, fallbackTitle: r.idea)
        }
        // Long videos: outline, then each chapter.
        let chapterCount = max(3, min(12, Int((r.minutes * 1.2).rounded())))
        let outline: Outline
        if let given, !given.chapters.isEmpty { outline = given } else {
        await status("Outlining \(chapterCount) chapters")
        let outlineReply = try await client.complete(system: style, messages: [ChatMessage(.user, """
        Plan a \(Int(r.minutes))-minute video about: \(r.idea)
        Reply with JSON only: {"title": "<click-worthy, under 60 characters>", "chapters": [{"title": "<2-5 words>", "points": "<what this chapter covers, one sentence>"}]} \
        with \(chapterCount) chapters. Chapter 1 is the hook and the promise; the last chapter pays it off.
        """)], maxTokens: 1500)
        guard let json = extractJSONObject(outlineReply), let data = json.data(using: .utf8),
              let made = try? JSONDecoder().decode(Outline.self, from: data), !made.chapters.isEmpty else {
            throw ExplainerGenerator.Failure.invalid("no outline in the reply")
        }
        outline = made
        }
        let per = max(80, words / outline.chapters.count)
        var parts: [String] = []
        for (i, ch) in outline.chapters.enumerated() {
            await status("Writing chapter \(i + 1) of \(outline.chapters.count): \(ch.title)")
            let before = parts.last.map { "The chapter before ended:\n" + String($0.suffix(600)) } ?? ""
            let reply = try await client.complete(system: style, messages: [ChatMessage(.user, """
            Video: \(outline.title). Outline: \(outline.chapters.enumerated().map { "\($0.offset + 1). \($0.element.title): \($0.element.points)" }.joined(separator: " "))
            \(before)
            Write chapter \(i + 1), "\(ch.title)" (\(ch.points)), about \(per) words of narration in plain paragraphs. \
            \(i == 0 ? (hook.map { "Open with exactly this hook, then continue: \($0)" } ?? "Start with the hook.") : "Carry on from the chapter before without repeating it.") \
            \(i == outline.chapters.count - 1 ? "Close the video." : "End on a line that pulls into the next chapter.") Narration only, no heading.
            """)], maxTokens: per * 3 + 300)
            parts.append("## \(ch.title)\n\n" + Self.clean(reply))
        }
        return (outline.title, parts.joined(separator: "\n\n"))
    }

    public struct Outline: Decodable, Hashable, Sendable {
        public struct Chapter: Decodable, Hashable, Sendable {
            public var title: String; public var points: String
            public init(title: String, points: String) { self.title = title; self.points = points }
        }
        public var title: String
        public var chapters: [Chapter]
        public init(title: String, chapters: [Chapter]) { self.title = title; self.chapters = chapters }
    }

    /// Models sometimes answer in JSON even when asked for plain text
    /// ({"title": …, "narration": …}): take the words out of it.
    static func unwrapJSON(_ reply: String) -> (title: String?, text: String)? {
        let t = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = t.hasPrefix("```") ? t.components(separatedBy: "\n").dropFirst().joined(separator: "\n") : t
        guard body.trimmingCharacters(in: .whitespaces).hasPrefix("{"), let json = extractJSONObject(body),
              let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return nil }
        func text(_ v: Any?) -> String? {
            if let s = v as? String, !s.isEmpty { return s }
            if let a = v as? [Any] {
                let parts = a.compactMap { ($0 as? String) ?? text(($0 as? [String: Any])?["text"] ?? ($0 as? [String: Any])?["narration"]) }
                return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
            }
            return nil
        }
        for key in ["narration", "script", "text", "content", "body", "paragraphs"] {
            if let words = text(obj[key]) { return (obj["title"] as? String, words) }
        }
        return nil
    }

    /// Removes what a model leaks around its narration: reasoning (`…</think>`)
    /// and the remains of a JSON wrapper (`{"text": "…"}`) it didn't finish.
    static func stripLeaks(_ s: String) -> String {
        var t = s
        if let r = t.range(of: "</think>", options: .backwards) { t = String(t[r.upperBound...]) }
        t = t.replacingOccurrences(of: #"<think>[\s\S]*$"#, with: "", options: .regularExpression)
        let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{") || trimmed.hasPrefix("\"") else { return t }
        t = trimmed.replacingOccurrences(of: #"^(?:"\w*"\s*:|[\s"{}\[\]:,])+"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[\s"}\]]+$"#, with: "", options: .regularExpression)
        return t.replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\\"", with: "\"")
    }

    static func clean(_ s: String) -> String {
        let s = stripLeaks(unwrapJSON(s)?.text ?? s)
        return s.components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") && !$0.hasPrefix("TITLE:") }
            .joined(separator: "\n")
            .replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func split(_ reply: String, fallbackTitle: String) -> (title: String, script: String) {
        var title = String(fallbackTitle.prefix(60))
        if let j = unwrapJSON(reply) { return (j.title.map { String($0.prefix(80)) } ?? title, clean(j.text)) }
        for line in reply.components(separatedBy: "\n") where line.hasPrefix("TITLE:") {
            title = line.dropFirst(6).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\"")))
        }
        return (title, clean(reply))
    }
}

/// Script → finished faceless plan: chapters, one voice track, shots cut to
/// the look's rhythm, and each shot designed by the planning model. Shared by
/// the app and the command line.
public struct FacelessBuilder: Sendable {
    public let settings: AppSettings
    public let templates: TemplateCatalog?
    public init(settings: AppSettings, templates: TemplateCatalog?) { self.settings = settings; self.templates = templates }

    public struct Report: Sendable, CustomStringConvertible {
        public var voiceSeconds = 0.0
        public var heard = 0.0
        public var shots = 0
        public var design: String = ""
        public var notes: [String] = []
        public var description: String {
            String(format: "%.1f s voice (%.0f%% words heard) · %d shots", voiceSeconds, heard * 100, shots)
                + (design.isEmpty ? "" : " · " + design) + notes.map { " · " + $0 }.joined()
        }
    }

    /// Sets the project's script and look, then builds what is out of date.
    public func build(_ project: inout Project, script: String, look: Look, package: ProjectPackage, design: Bool = true,
                      status: @escaping @Sendable (String) async -> Void = { _ in }) async throws -> Report {
        project.kind = .faceless
        if project.formats.isEmpty { project.formats = look.defaultFormats }
        var plan = project.faceless ?? FacelessPlan(look: look.id, chapters: [])
        let lookChanged = plan.look != look.id
        plan.look = look.id
        plan.chapters = FacelessPlan.chapters(from: script)
        if plan.sound.music == nil, let mood = look.music { plan.sound.music = "bed:" + mood }
        if !FileManager.default.fileExists(atPath: package.url.path) {
            _ = try ProjectPackage.create(at: package.url, project: project)
        }
        var report = Report()
        let voiceChanged = !plan.voiceIsCurrent || plan.voiceTrack?.voice != project.voice
        if voiceChanged {
            plan.voiceTrack = try await VoiceTrackBuilder(settings: settings).build(script: plan.script, voice: project.voice,
                                                                                    into: package, status: status)
        }
        guard let track = plan.voiceTrack else { throw CocoaError(.featureUnsupported) }
        report.voiceSeconds = track.duration; report.heard = track.heardFraction
        report.notes = track.fallbacks
        if voiceChanged || lookChanged || plan.shots.isEmpty {
            let range = look.shotRange(for: project.formats.first ?? project.aspect)
            plan.shots = ShotPlanner.plan(track, minSeconds: range.min, maxSeconds: range.max)
            ShotFiller.fill(&plan, look: look)
            if design {
                do {
                    let r = try await ShotDesigner(look: look, templates: templates, settings: settings)
                        .design(&plan, title: project.title, status: status)
                    report.design = r.description
                } catch { report.design = "shots kept simple: \(error)" }
            }
        }
        report.shots = plan.shots.count
        project.faceless = plan
        try package.save(project)
        package.pruneMedia(keeping: project)
        return report
    }
}
