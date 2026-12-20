import Foundation

/// A script shoot-out: several of your models each pitch the video (title,
/// hook, chapter plan), then score each other's pitches without knowing whose
/// is whose. You pick one; only then is the full script written from it.
public struct ScriptShootout: Sendable {
    public struct Score: Codable, Hashable, Sendable {
        public var hook = 0.0, retention = 0.0, clarity = 0.0, accuracy = 0.0
        /// What the video delivers once the hook has people watching.
        public var content: Double { (retention + clarity + accuracy) / 3 }
        /// Hook and content count equally, and a great hook can't carry weak
        /// content: the total stays within 1.5 points of the content score.
        public var total: Double { min((hook + content) / 2, content + 1.5) }
    }

    public struct Pitch: Identifiable, Hashable, Sendable {
        public var id: String { profileID }
        /// The profile and model that wrote it ("nvidia-nemotron-vl|moonshotai/kimi-k3.1-pro").
        public var profileID: String
        public var model: String
        public var modelName: String
        public var title: String
        public var hook: String
        public var chapters: [ScriptWriter.Outline.Chapter]
        public var score = Score()
        /// One line from each judge on why.
        public var notes: [String] = []
        public var judges = 0
    }

    public let settings: AppSettings
    public init(settings: AppSettings) { self.settings = settings }

    /// Up to `count` different writers: the writing model first, then your other
    /// ready providers, then strong writers your providers also serve (one key,
    /// several models), so a single NVIDIA key still gives a real contest.
    public func contenders(count: Int = 3) async -> [ModelProfile] {
        let first = settings.model(for: .writing) ?? settings.model(for: .planning)
        var out: [ModelProfile] = first.flatMap { $0.isReady ? [$0] : nil } ?? []
        let limit = count + 2   // spares, in case a provider is down
        func add(_ m: ModelProfile) {
            guard out.count < limit, !out.contains(where: { Self.key($0) == Self.key(m) || $0.model == m.model }) else { return }
            out.append(m)
        }
        // Other strong writers the first provider serves come next (they share its working key)…
        if let base = out.first {
            for m in await Self.alternates(of: base, count: 3) where out.count < 3 { add(m) }
        }
        // …then your other providers.
        for m in settings.models where m.isReady && m.enabled && m.endpoint?.baseURL.host?.hasPrefix("127.") != true { add(m) }
        return out
    }

    public static func key(_ p: ModelProfile) -> String { p.id + "|" + p.model }

    /// Other strong models the same provider serves with the same key, fast ones
    /// first, with thinking off: stand-ins when the chosen model is slow or busy.
    public static func alternates(of base: ModelProfile, count: Int) async -> [ModelProfile] {
        guard let endpoint = base.endpoint, !["127.0.0.1", "localhost", "::1"].contains(endpoint.baseURL.host ?? "") else { return [] }
        let preferred = ["qwen", "kimi", "glm", "deepseek", "minimax", "step-", "llama-4", "mistral-large", "nemotron-3-ultra", "gemini", "claude", "gpt"]
        let offered = ((try? await ModelClient(endpoint).availableModels()) ?? []).map(\.id).filter { ModelClient.isChatModel($0) }
        var out: [ModelProfile] = []
        for key in preferred where out.count < count {
            guard let id = offered.first(where: { $0.lowercased().contains(key) && !$0.lowercased().contains("mini") }),
                  id != base.model else { continue }
            var m = base; m.model = id; m.name = shortName(id); m.thinkingOff = true
            out.append(m)
        }
        return out
    }

    /// "moonshotai/kimi-k3.1-pro" → "Kimi K3.1 Pro".
    static func shortName(_ id: String) -> String {
        let last = id.split(separator: "/").last.map(String.init) ?? id
        return last.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    public func run(_ r: ScriptWriter.Request, profiles: [ModelProfile],
                    status: @escaping @Sendable (String) async -> Void = { _ in },
                    arrived: @escaping @Sendable ([Pitch]) async -> Void = { _ in }) async throws -> [Pitch] {
        let chapterCount = r.minutes <= 2.5 ? 1 : max(3, min(12, Int((r.minutes * 1.2).rounded())))
        let wanted = 3
        await status("\(min(wanted, profiles.count)) models are pitching")
        var pitches = await withTaskGroup(of: Pitch?.self) { group in
            for p in profiles {
                group.addTask {
                    do { return try await Self.limited(seconds: 45) { try await pitch(r, profile: p, chapters: chapterCount) } }
                    catch { await status("\(p.name) couldn't pitch: \(String(describing: error).prefix(160))"); return nil }
                }
            }
            var out: [Pitch] = []
            // Stop waiting once enough pitches are in: slower spares are dropped.
            while let p = await group.next() {
                if let p { out.append(p); await arrived(out); await status("\(out.count) of \(min(wanted, profiles.count)) pitches in") }
                if out.count >= wanted { group.cancelAll(); break }
            }
            return out
        }
        guard !pitches.isEmpty else { throw ExplainerGenerator.Failure.invalid("none of the models answered with a pitch") }
        pitches.sort { a, b in (profiles.firstIndex { Self.key($0) == a.profileID } ?? 0) < (profiles.firstIndex { Self.key($0) == b.profileID } ?? 0) }
        pitches = Array(pitches.prefix(wanted))   // spares only count when a contender failed
        guard pitches.count > 1 else { return pitches }

        await status("Scoring: each model judges the others' pitches")
        let entries = pitches
        let judged = await withTaskGroup(of: (String, [Int: (Score, String)]).self) { group in
            for judge in profiles where entries.contains(where: { $0.profileID == Self.key(judge) }) {
                group.addTask { (Self.key(judge), (try? await Self.limited(seconds: 40) { try await score(entries, by: judge, request: r) }) ?? [:]) }
            }
            var out: [(String, [Int: (Score, String)])] = []
            for await j in group { out.append(j) }
            return out
        }
        for (judgeID, scores) in judged {
            for (i, (s, why)) in scores where i < pitches.count && pitches[i].profileID != judgeID {
                let n = Double(pitches[i].judges)
                var t = pitches[i].score
                t.hook = (t.hook * n + s.hook) / (n + 1); t.retention = (t.retention * n + s.retention) / (n + 1)
                t.clarity = (t.clarity * n + s.clarity) / (n + 1); t.accuracy = (t.accuracy * n + s.accuracy) / (n + 1)
                pitches[i].score = t
                pitches[i].judges += 1
                if !why.isEmpty { pitches[i].notes.append(why) }
            }
        }
        return pitches.sorted { $0.score.total > $1.score.total }
    }

    private func pitch(_ r: ScriptWriter.Request, profile: ModelProfile, chapters: Int) async throws -> Pitch {
        guard let endpoint = profile.endpoint else { throw ExplainerGenerator.Failure.noModel("pitch") }
        let client = ModelClient(endpoint, step: "Script shoot-out")
        let reply = try await Self.retrying { try await client.complete(system: """
        You pitch faceless YouTube videos that people watch to the end. Hooks open with the most surprising fact or a sharp \
        question in two sentences. Plans keep a curiosity gap open until the last chapter.\(r.audience.isEmpty ? "" : " Audience: \(r.audience).")
        """, messages: [ChatMessage(.user, """
        Pitch a \(r.minutes < 1.5 ? "\(Int(r.minutes * 60))-second" : "\(Int(r.minutes))-minute") video about: \(r.idea)
        Reply with JSON only: {"title": "<click-worthy, under 60 characters>", "hook": "<the first 40-60 words of narration, exactly as spoken>", \
        "chapters": [{"title": "<2-5 words>", "points": "<what it covers, one sentence>"}]} with \(chapters) chapter\(chapters == 1 ? "" : "s").
        """)], maxTokens: 4000) }
        guard let json = extractJSONObject(reply), let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let title = obj["title"] as? String, let hook = obj["hook"] as? String else {
            throw ExplainerGenerator.Failure.invalid("no pitch from \(profile.name): \(reply.prefix(200))")
        }
        let list = (obj["chapters"] as? [[String: Any]] ?? []).compactMap { c -> ScriptWriter.Outline.Chapter? in
            guard let t = c["title"] as? String else { return nil }
            return .init(title: t, points: c["points"] as? String ?? "")
        }
        return Pitch(profileID: Self.key(profile), model: profile.model, modelName: profile.name, title: title,
                     hook: ScriptWriter.clean(hook), chapters: list.isEmpty ? [.init(title: title, points: r.idea)] : list)
    }

    /// One judge scores every pitch 1–10 per criterion, blind (labelled A, B, C).
    private func score(_ pitches: [Pitch], by judge: ModelProfile, request r: ScriptWriter.Request) async throws -> [Int: (Score, String)] {
        guard let endpoint = judge.endpoint else { return [:] }
        let labels = ["A", "B", "C", "D"]
        let listing = pitches.enumerated().map { i, p in
            "\(labels[i]). Title: \(p.title)\nHook: \(p.hook)\nPlan: " + p.chapters.map { "\($0.title) (\($0.points))" }.joined(separator: "; ")
        }.joined(separator: "\n\n")
        let judgeClient = ModelClient(endpoint, step: "Script shoot-out")
        let reply = try await Self.retrying { try await judgeClient.complete(system: """
        You are a strict YouTube retention editor. Score honestly; most pitches are 5-7, a 9 must be exceptional.
        """, messages: [ChatMessage(.user, """
        Video idea: \(r.idea)
        \(listing)

        Score each pitch 1-10 on hook (would you keep watching after 5 seconds), retention (does the plan keep a reason to stay), \
        clarity (easy to follow when heard, not read) and accuracy (claims that hold up). Reply with JSON only: \
        {"A": {"hook": n, "retention": n, "clarity": n, "accuracy": n, "why": "<one short sentence>"}, ...}
        """)], maxTokens: 3000) }
        guard let json = extractJSONObject(reply), let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return [:] }
        var out: [Int: (Score, String)] = [:]
        for (i, label) in labels.prefix(pitches.count).enumerated() {
            guard let s = obj[label] as? [String: Any] else { continue }
            func n(_ k: String) -> Double { min(10, max(0, (s[k] as? Double) ?? Double(s[k] as? Int ?? 0))) }
            out[i] = (Score(hook: n("hook"), retention: n("retention"), clarity: n("clarity"), accuracy: n("accuracy")),
                      s["why"] as? String ?? "")
        }
        return out
    }

    struct TimedOut: Error, CustomStringConvertible { var description: String { "took too long" } }

    /// Runs `work`, giving up after `seconds` so one slow model can't hold up the rest.
    static func limited<T: Sendable>(seconds: Double, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask { try await Task.sleep(for: .seconds(seconds)); throw TimedOut() }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw TimedOut() }
            return first
        }
    }

    /// Busy servers (429, 502, 503) get two more tries.
    public static func retrying<T: Sendable>(_ work: @Sendable () async throws -> T) async throws -> T {
        for wait in [3.0, 8.0] {
            do { return try await work() } catch {
                let e = String(describing: error)
                guard ["HTTP 429", "HTTP 502", "HTTP 503", "HTTP 504"].contains(where: e.contains) else { throw error }
                try await Task.sleep(for: .seconds(wait))
            }
        }
        return try await work()
    }
}
