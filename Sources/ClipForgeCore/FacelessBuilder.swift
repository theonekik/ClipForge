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
        /// How fast the chosen voice speaks, pauses included.
        public var wordsPerMinute: Double = ScriptWriter.wordsPerMinute
        public init(idea: String, minutes: Double, audience: String = "", lookName: String = "", wordsPerMinute: Double? = nil) {
            self.idea = idea; self.minutes = minutes; self.audience = audience; self.lookName = lookName
            if let wordsPerMinute { self.wordsPerMinute = wordsPerMinute }
        }
    }

    public let profile: ModelProfile?
    public init(settings: AppSettings) { profile = settings.model(for: .writing) ?? settings.model(for: .planning) }
    /// Writes with a chosen model (the shoot-out's winner).
    public init(profile: ModelProfile?) { self.profile = profile }

    /// Writers to try in order: the chosen one, then your writing and planning
    /// models, each also with thinking off (a reasoning model can spend its whole
    /// reply thinking), so one busy or slow model doesn't stop the video.
    public static func writers(preferred: ModelProfile?, settings: AppSettings) -> [ModelProfile] {
        writers(preferred: preferred.map { [$0] } ?? [], settings: settings)
    }

    /// `preferred` in order (the chosen pitch's model, then the other pitches' models),
    /// then your writing and planning models.
    public static func writers(preferred: [ModelProfile], settings: AppSettings) -> [ModelProfile] {
        var out: [ModelProfile] = []
        func add(_ m: ModelProfile?) {
            guard let m, m.isReady, !out.contains(where: { $0.id == m.id && $0.model == m.model && ($0.thinkingOff ?? false) == (m.thinkingOff ?? false) }) else { return }
            out.append(m)
        }
        // Chosen pitch models first, as they are (they already wrote with these settings).
        for m in preferred { add(m) }
        // Your writing and planning models: thinking off first. Narration doesn't need
        // reasoning, and a reasoning model can spend a whole reply thinking.
        for m in [settings.model(for: .writing), settings.model(for: .planning)].compactMap({ $0 }) {
            if m.thinkingOff != true { var quiet = m; quiet.thinkingOff = true; add(quiet) }
            add(m)
        }
        return out
    }

    /// Writes with the first writer that succeeds; says which one did.
    public static func write(_ r: Request, writers: [ModelProfile], outline: Outline? = nil, hook: String? = nil,
                             status: @escaping @Sendable (String) async -> Void = { _ in }) async throws
        -> (title: String, script: String, writer: String) {
        var last: Error = ExplainerGenerator.Failure.noModel("script writing")
        // Fast stand-ins on the first writer's key go right after it.
        var writers = writers
        if let first = writers.first {
            let extra = await ScriptShootout.alternates(of: first, count: 2)
                .filter { a in !writers.contains { $0.id == a.id && $0.model == a.model } }
            writers.insert(contentsOf: extra, at: 1)
        }
        for (i, w) in writers.enumerated() {
            if i > 0 { await status("\(writers[i - 1].name) didn't finish, so \(w.name)\(w.thinkingOff == true ? " (thinking off)" : "") is writing") }
            do {
                let limit = 60 + r.minutes * 25   // longer videos have more chapters to write
                let made = try await ScriptShootout.limited(seconds: limit) {
                    try await ScriptShootout.retrying {
                        let result = try await ScriptWriter(profile: w).write(r, outline: outline, hook: hook, status: status)
                        guard !Self.echoesInstructions(result.script) else {
                            throw ExplainerGenerator.Failure.invalid("The writer returned instructions instead of narration")
                        }
                        let expected = Int(r.minutes * r.wordsPerMinute)
                        guard Self.wordCount(result.script) >= max(1, expected * 2 / 3) else {
                            throw ExplainerGenerator.Failure.invalid("The script is too short for the requested video length")
                        }
                        return result
                    }
                }
                return (made.title, made.script, w.name)
            } catch is CancellationError { throw CancellationError() }
            catch { last = error; FileHandle.standardError.write(Data("writer \(w.name) failed: \(String(describing: error).prefix(300))\n".utf8)) }
        }
        throw last
    }

    static func echoesInstructions(_ text: String) -> Bool {
        let normalized = text.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return normalized.contains("you write narration for faceless youtube videos")
            || normalized.contains("first line: title: <a click-worthy title")
            || normalized.range(of: #"write a narration of [0-9]+ words \(no more than"#, options: .regularExpression) != nil
    }

    /// Measured on finished videos (words ÷ narrated minutes, pauses included).
    public static let wordsPerMinute = 160.0

    /// The speaking rate for a voice engine.
    public static func wordsPerMinute(engine: String?, settings: AppSettings) -> Double {
        switch settings.speechEngines.first(where: { $0.id == engine })?.kind {
        case .edge: 152
        case .gemini, .elevenLabs: 155
        case .fishAudio: 150
        default: wordsPerMinute
        }
    }

    public func write(_ r: Request, outline given: Outline? = nil, hook: String? = nil,
                      status: @Sendable (String) async -> Void = { _ in }) async throws -> (title: String, script: String) {
        guard let profile, profile.isReady, let endpoint = profile.endpoint else {
            throw ExplainerGenerator.Failure.noModel("script writing")
        }
        let client = ModelClient(endpoint, step: "Script writing")
        // Short, simple-model narration often speaks faster than the average voice rate.
        let basicLocal = !profile.needsKey && profile.kind == .openAICompatible
        let words = Int(r.minutes * r.wordsPerMinute * (basicLocal && r.minutes <= 2.5 ? 1.18 : 1))
        let style = """
        You write narration for faceless YouTube videos\(r.lookName.isEmpty ? "" : " illustrated in the style \"\(r.lookName)\"").
        Rules: spoken English, short sentences, concrete examples and numbers, one idea per paragraph, no stage directions, \
        no emojis, no "in this video". Open with a hook in the first two sentences: the most surprising fact or a sharp question. \
        Keep a curiosity gap open until the end. End with one memorable line, not a sales pitch.\(r.audience.isEmpty ? "" : " Audience: \(r.audience).")
        """
        // Basic keyless local models respond more reliably to a short, direct prompt.
        if r.minutes <= 2.5, !profile.needsKey, profile.kind == .openAICompatible, given == nil, hook == nil {
            await status("Writing the script")
            let reply = try await ScriptShootout.retrying {
                try await client.complete(system: "Write a factual voiceover script. Output only the script.", messages: [ChatMessage(.user,
                    "Write about \(words) words about: \(r.idea). Write at least \(max(4, words / 15)) complete sentences in several paragraphs.")], maxTokens: words * 3 + 400)
            }
            var script = Self.tidy(Self.clean(reply), maxWords: words)
            for _ in 0..<3 where Self.wordCount(script) < Int(Double(words) * 0.9) {
                let remaining = max(25, words - Self.wordCount(script))
                await status("Adding details to reach the requested length")
                let existing = script
                let continuation = try await ScriptShootout.retrying {
                    try await client.complete(system: "Write a factual voiceover script. Output only new narration.", messages: [ChatMessage(.user,
                        "Continue this script about \(r.idea). Add about \(remaining) words with new details. Do not repeat the existing text. Write complete sentences.\n\n\(existing)")], maxTokens: remaining * 4 + 200)
                }
                let extra = Self.tidy(Self.clean(continuation), maxWords: remaining * 2)
                guard !extra.isEmpty, !Self.echoesInstructions(extra), !existing.lowercased().contains(extra.lowercased()) else { break }
                script = Self.tidy(existing + "\n\n" + extra, maxWords: words)
            }
            guard Self.wordCount(script) >= Int(Double(words) * 0.9) else {
                throw ExplainerGenerator.Failure.invalid("The local model could not write enough narration for the requested length")
            }
            return (r.idea, script)
        }
        // Short videos: one pass.
        if r.minutes <= 2.5 {
            if let given, let hook {
                await status("Writing the script")
                let reply = try await ScriptShootout.retrying { try await client.complete(system: style, messages: [ChatMessage(.user, """
                Write a narration of \(words) words (no more than \(Int(Double(words) * 1.05))) titled "\(given.title)" about: \(r.idea)
                It must open with exactly this hook: \(hook)
                The last paragraph wraps the video up with a closing line.
                Narration only, in plain paragraphs.
                """)], maxTokens: words * 3 + 400) }
                return (given.title, try await fit(Self.clean(reply), words: words, client: client, style: style, status: status))
            }
            await status("Writing the script")
            let reply = try await ScriptShootout.retrying { try await client.complete(system: style, messages: [ChatMessage(.user, """
            Write a narration of \(words) words (no more than \(Int(Double(words) * 1.05))) about: \(r.idea)
            The last paragraph wraps the video up with a closing line.
            First line: TITLE: <a click-worthy title under 60 characters>. Then the narration in plain paragraphs.
            """)], maxTokens: words * 3 + 400) }
            let made = Self.split(reply, fallbackTitle: r.idea)
            return (made.title, try await fit(made.script, words: words, client: client, style: style, status: status))
        }
        // Long videos: outline, then each chapter.
        let chapterCount = max(3, min(12, Int((r.minutes * 1.2).rounded())))
        let outline: Outline
        if let given, !given.chapters.isEmpty { outline = given } else {
        await status("Outlining \(chapterCount) chapters")
        var made: Outline?
        for attempt in 0..<3 where made == nil {
            if attempt > 0 { await status("Outlining again (the reply couldn't be read)") }
            // A reasoning model can spend a short budget thinking: give it more room each try.
            let outlineReply: String
            do { outlineReply = try await ScriptShootout.retrying { try await client.complete(system: style, messages: [ChatMessage(.user, """
            Plan a \(Int(r.minutes))-minute video about: \(r.idea)
            Reply with JSON only: {"title": "<click-worthy, under 60 characters>", "chapters": [{"title": "<2-5 words>", "points": "<what this chapter covers, one sentence>"}]} \
            with \(chapterCount) chapters. Chapter 1 is the hook and the promise; the last chapter pays it off.
            """)], maxTokens: 2500 * (attempt + 1) + (attempt > 0 ? 4000 : 0)) } } catch where attempt < 2 { continue }
            if let json = extractJSONObject(outlineReply), let data = json.data(using: .utf8),
               let o = try? JSONDecoder().decode(Outline.self, from: data), !o.chapters.isEmpty { made = o }
        }
        guard let made else { throw ExplainerGenerator.Failure.invalid("no outline in the reply") }
        outline = made
        }
        let per = max(80, words / outline.chapters.count)
        var parts: [String] = []
        for (i, ch) in outline.chapters.enumerated() {
            await status("Writing chapter \(i + 1) of \(outline.chapters.count): \(ch.title)")
            let before = parts.last.map { "The chapter before ended:\n" + String($0.suffix(600)) } ?? ""
            let reply = try await ScriptShootout.retrying { try await client.complete(system: style, messages: [ChatMessage(.user, """
            Video: \(outline.title). Outline: \(outline.chapters.enumerated().map { "\($0.offset + 1). \($0.element.title): \($0.element.points)" }.joined(separator: " "))
            \(before)
            Write chapter \(i + 1), "\(ch.title)" (\(ch.points)): \(per) words of narration (at least \(Int(Double(per) * 0.95)), at most \(Int(Double(per) * 1.08))), in plain paragraphs. \
            \(i == 0 ? (hook.map { "Open with exactly this hook, then continue: \($0)" } ?? "Start with the hook.") : "Carry on from the chapter before without repeating it.") \
            \(i == outline.chapters.count - 1 ? "This is the last chapter: pay off the promise and close the video with a memorable final line." : "End on a line that pulls into the next chapter.") Narration only, no heading.
            """)], maxTokens: per * 3 + 300) }
            var text = Self.tidy(Self.clean(reply), maxWords: per * 2)
            // Keep each chapter to its share, so the whole lands on the asked length.
            let have = Self.wordCount(text)
            if have > Int(Double(per) * 1.15) || have < Int(Double(per) * 0.88) {
                text = try await fit(text, words: per, client: client, style: style, status: status,
                                     closing: i == outline.chapters.count - 1)
            }
            parts.append("## \(ch.title)\n\n" + Self.tidy(text, maxWords: per))
        }
        return (outline.title, parts.joined(separator: "\n\n"))
    }

    /// Cleans what models get wrong with length: sentences said twice (a model
    /// stuck in a loop), an unfinished last sentence, and overshoot. Over
    /// budget, sentences come out of the middle, so the opening and the
    /// closing lines stay.
    static func tidy(_ text: String, maxWords: Int) -> String {
        var paragraphs: [[String]] = []
        var seen = Set<String>()
        for para in text.components(separatedBy: "\n\n") {
            var kept: [String] = []
            para.enumerateSubstrings(in: para.startIndex..., options: .bySentences) { sub, _, _, _ in
                guard let raw = sub?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return }
                let key = raw.lowercased().filter { $0.isLetter || $0.isNumber }
                guard key.count < 12 || seen.insert(key).inserted else { return }
                kept.append(raw)
            }
            if !kept.isEmpty { paragraphs.append(kept) }
        }
        // An unfinished last sentence goes.
        if let last = paragraphs.last?.last, let end = last.last, !".!?\"'”’…)".contains(end) {
            paragraphs[paragraphs.count - 1].removeLast()
            if paragraphs.last?.isEmpty == true { paragraphs.removeLast() }
        }
        func count() -> Int { paragraphs.flatMap { $0 }.reduce(0) { $0 + wordCount($1) } }
        let limit = Int(Double(maxWords) * 1.06)
        while count() > limit {
            let flat = paragraphs.enumerated().flatMap { p, list in list.indices.map { (p, $0) } }
            guard flat.count > 5 else { break }
            let (p, i) = flat[flat.count / 2]
            paragraphs[p].remove(at: i)
            if paragraphs[p].isEmpty { paragraphs.remove(at: p) }
        }
        return paragraphs.map { $0.joined(separator: " ") }.joined(separator: "\n\n")
    }

    public static func wordCount(_ s: String) -> Int {
        s.split { $0.isWhitespace }.filter { !$0.hasPrefix("#") }.count
    }

    /// Brings a narration to about `words` words: tightens a long one, fills out a
    /// short one, always keeping the hook and a proper closing line. Up to two passes.
    func fit(_ text: String, words: Int, client: ModelClient, style: String,
             status: @Sendable (String) async -> Void, closing: Bool = true) async throws -> String {
        var out = text
        for _ in 0..<2 {
            let have = Self.wordCount(out)
            let ratio = Double(have) / Double(max(1, words))
            guard ratio > 1.06 || ratio < 0.88 else { break }
            let current = out
            await status(ratio > 1 ? "Tightening the script to fit the length (\(have) → \(words) words)"
                                   : "Filling out the script to fit the length (\(have) → \(words) words)")
            let reply = try await ScriptShootout.retrying { try await client.complete(system: style, messages: [ChatMessage(.user, """
            \(ratio > 1 ? "Cut" : "Expand") this narration to \(words) words (between \(Int(Double(words) * 0.92)) and \(Int(Double(words) * 1.05))). \
            Keep the opening hook\(closing ? " and end with a clear, satisfying closing line, never mid-thought" : ""). \
            \(ratio > 1 ? "Remove repetition and the weakest examples first." : "Add one concrete example or detail, not filler.") \
            Narration only, in plain paragraphs.

            \(current)
            """)], maxTokens: words * 3 + 400) }
            let next = Self.clean(reply)
            guard Self.wordCount(next) > words / 3 else { break }
            out = next
        }
        return Self.tidy(out, maxWords: words)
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
        for raw in reply.components(separatedBy: "\n") {
            // "TITLE: x", "**Title:** x", "# TITLE: x" all count.
            let line = raw.replacingOccurrences(of: "*", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "# ").union(.whitespaces))
            guard line.lowercased().hasPrefix("title:") else { continue }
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
