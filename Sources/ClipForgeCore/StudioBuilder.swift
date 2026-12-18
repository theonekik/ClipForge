import Foundation

/// Who builds a Studio look: a signed-in coding app that edits files itself
/// (Claude Code, Antigravity, Codex), or any API model, which writes the files
/// in one reply. Claude Code is preferred; the rest stand in when it's missing,
/// out of plan or failing. The user can pick one in Settings → Models.
public enum StudioBuilder: Sendable, CustomStringConvertible {
    case agent(AgentCLI, model: String?)
    case api(ModelProfile)

    public var description: String {
        switch self {
        case .agent(let a, let m): m.map { "\(a.label) (\(AgentCLI.displayName($0)))" } ?? a.label
        case .api(let p): p.name
        }
    }

    /// Something can build a look on this Mac.
    public static var available: Bool { !current.isEmpty }
    /// The first builder's name, for "X builds the look" in the app.
    public static var firstName: String { current.first?.description ?? "Claude Code" }

    /// The list for the saved settings, worked out at most every few seconds (views ask often).
    nonisolated(unsafe) private static var cache: (Date, [StudioBuilder])?
    private static let lock = NSLock()
    static var current: [StudioBuilder] {
        lock.lock(); defer { lock.unlock() }
        if let (at, list) = cache, Date().timeIntervalSince(at) < 5 { return list }
        let list = ordered(settings: .load())
        cache = (Date(), list)
        return list
    }

    /// In the order to try: the chosen one, then Claude Code, Antigravity, Codex, then API models.
    public static func ordered(settings: AppSettings, claudeModel: String? = nil) -> [StudioBuilder] {
        var out: [StudioBuilder] = []
        var seen = Set<String>()
        func add(_ id: String, model: String?) {
            guard !seen.contains(id), let p = settings.model(id) else { return }
            if let agent = p.agent {
                guard agent.isInstalled, p.enabled else { return }
                out.append(.agent(agent, model: model)); seen.insert(id)
            } else if p.isReady, !(p.baseURL.contains("127.0.0.1") || p.baseURL.contains("localhost")) {
                var q = p
                if let model { q.model = model; q.thinkingOff = true; q.name = "\(model.split(separator: "/").last ?? "") (\(p.name))" }
                out.append(.api(q)); seen.insert(id)
            }
        }
        if let chosen = settings.studioBuilder, !chosen.isEmpty { add(chosen, model: settings.studioBuilderModel) }
        // Testing: CLIPFORGE_STUDIO_ONLY=1 tries the chosen builder alone.
        if ProcessInfo.processInfo.environment["CLIPFORGE_STUDIO_ONLY"] != nil, !out.isEmpty { return out }
        add("claude-code", model: claudeModel)
        add("antigravity", model: nil)
        add("codex", model: nil)
        for t in [ModelTask.planning, .writing] { if let id = settings.taskModels[t.rawValue] { add(id, model: nil) } }
        for p in settings.models { add(p.id, model: nil) }
        return out
    }
}

extension Studio {
    enum Round { case build, fix([String]), improve([String]) }

    static func agentPrompt(_ round: Round) -> String {
        switch round {
        case .build:
            "Read BRIEF.md in this folder and build the look it describes. Work until index.html and look.json are complete and follow the contract. Finish with a one-paragraph summary."
        case .fix(let problems):
            "The look you built in this folder fails ClipForge's check:\n- " + problems.joined(separator: "\n- ")
                + "\nFix it (BRIEF.md has the contract). Check stills are in check/. Finish with a one-paragraph summary."
        case .improve(let notes):
            "This folder holds a ClipForge look (BRIEF.md has the contract and the quality bar). "
                + "Here is what to improve, from watching a real video made with it and from ClipForge's check:\n- "
                + notes.joined(separator: "\n- ")
                + "\nKeep what works; change what these points name. Finish with a one-paragraph summary of what you changed."
        }
    }

    /// One round with one builder, in the look's folder. Throws when the builder can't work at all.
    static func round(_ builder: StudioBuilder, _ round: Round, dir: URL, addDirs: [URL], step: String,
                      status: @escaping @Sendable (String) async -> Void) async throws {
        let n = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix("studio-log-") }.count + 1
        let log = dir.appendingPathComponent("studio-log-\(n).jsonl")
        switch builder {
        case .agent(let agent, let model):
            guard let exe = agent.path else { throw StudioError.failed("\(agent.label) isn't installed") }
            var prompt = agentPrompt(round)
            if agent == .antigravity {
                // Its headless mode refuses most shell commands, so the style's files go into the folder
                // for its file tools (removed again once the look is done).
                let copy = dir.appendingPathComponent("style")
                if addDirs.count > 1, let style = addDirs.first,
                   !FileManager.default.fileExists(atPath: copy.path) {
                    try? FileManager.default.copyItem(at: style, to: copy)
                }
                prompt += "\n\nUse your file tools to read and write. Shell commands are blocked here, except simple ls, cat, head, node, mkdir and cp (no pipes or &&). A copy of the style's files is in style/ in this folder."
            }
            var args: [String]
            switch agent {
            case .claude:
                args = ["-p", prompt, "--output-format", "stream-json", "--verbose", "--permission-mode", "acceptEdits",
                        "--allowedTools", "Read", "Write", "Edit", "MultiEdit", "Glob", "Grep", "LS",
                        "Bash(ls:*)", "Bash(cp:*)", "Bash(mkdir:*)", "Bash(node:*)", "Bash(cat:*)", "Bash(head:*)"]
                for d in addDirs { args += ["--add-dir", d.path] }
            case .antigravity:
                // Headless mode can't ask: allow the same few safe commands Claude Code gets.
                // Reading is allowed across ClipForge's own folders (other looks are good examples).
                let readable = [root.path, LookCatalog.userRoot.path] + addDirs.map(\.path)
                let allow = ["command(ls)", "command(cat)", "command(head)", "command(node)", "command(mkdir)", "command(cp)",
                             "command(find)", "command(wc)"] + readable.map { "read_file(\($0))" }
                let settingsJSON = String(decoding: try JSONSerialization.data(withJSONObject: ["permissions": ["allow": allow]]), as: UTF8.self)
                args = ["-p", prompt, "--mode", "accept-edits", "--output-format", "stream-json", "--settings", settingsJSON]
                for d in addDirs { args += ["--add-dir", d.path] }
            case .codex:
                args = ["exec", "--sandbox", "workspace-write", "--skip-git-repo-check", "-C", dir.path]
                for d in addDirs { args += ["--add-dir", d.path] }
            }
            if let model { args += ["--model", model] }
            if agent == .codex { args.append(prompt) }
            let started = Date()
            let out = try await run(exe, args, cwd: dir) { line in
                if agent == .claude, let s = streamStatus(line) { await status(s) }
                else if agent != .claude {
                    await status("\(agent.label) is building the look (\(Int(Date().timeIntervalSince(started) / 60)) min)")
                }
            }
            try? out.text.write(to: log, atomically: true, encoding: .utf8)
            switch agent {
            case .claude:
                recordUsage(out.text, step: step)
                if let e = claudeError(out.text) { throw StudioError.failed(e) }
            case .antigravity:
                let result = out.text.split(separator: "\n").reversed().lazy.compactMap { line -> [String: Any]? in
                    (try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])?["result"] as? [String: Any]
                }.first
                if let r = result, (r["status"] as? String) != "SUCCESS" {
                    throw StudioError.failed("Antigravity: \(r["error"] ?? r["status"] ?? "stopped")")
                }
            case .codex:
                if out.status != 0, let e = out.text.split(separator: "\n").last(where: { $0.contains("ERROR") }) {
                    throw StudioError.failed("Codex: \(e)")
                }
            }
            if out.status != 0 { throw StudioError.failed("\(agent.label) stopped (exit \(out.status)). Log: \(log.path)") }
        case .api(let profile):
            await status("\(profile.name) is writing the look")
            try await apiRound(profile, round, dir: dir, step: step, log: log)
        }
    }

    // MARK: API models: the whole look in one reply

    static func apiRound(_ profile: ModelProfile, _ round: Round, dir: URL, step: String, log: URL) async throws {
        guard let endpoint = profile.endpoint else { throw StudioError.failed("\(profile.name) has no server address") }
        func read(_ path: String, limit: Int = 60_000) -> String {
            let s = (try? String(contentsOf: dir.appendingPathComponent(path), encoding: .utf8)) ?? ""
            return s.count > limit ? String(s.prefix(limit)) + "\n…(cut)" : s
        }
        var prompt = "Everything below is already here for you: don't try to open files. Answer with the complete files only (format at the end).\n\n" + read("BRIEF.md")
        // The style's guide and the reference look, inline: an API model can't open files.
        if let guidePath = prompt.range(of: #"Read the style guide: `([^`]+)`"#, options: .regularExpression)
            .map({ String(prompt[$0]).components(separatedBy: "`")[1] }),
           let guide = try? String(contentsOfFile: guidePath, encoding: .utf8) {
            prompt += "\n\n## The style guide\n\n" + String(guide.prefix(30_000))
        }
        prompt += "\n\n## The reference look\n"
        for f in ["look.json", "index.html", "engine.js", "cairo.js"] {
            prompt += "\n### reference/\(f)\n```\n\(read("reference/\(f)"))\n```\n"
        }
        prompt += "\n### reference/sample-params-16x9.json (start)\n```\n\(read("reference/sample-params-16x9.json", limit: 4000))\n```\n"
        switch round {
        case .build: break
        case .fix(let notes), .improve(let notes):
            prompt += "\n## Your current look\n"
            for f in ["look.json", "index.html"] + extraFiles(dir) { prompt += "\n### \(f)\n```\n\(read(f))\n```\n" }
            prompt += "\n## Fix these\n- " + notes.joined(separator: "\n- ") + "\n"
        }
        prompt += """

        ## How to answer
        You can't run commands: answer with the complete files, each as
        === FILE: name ===
        (the whole file)
        === END ===
        Write look.json and index.html, plus any .js files index.html loads (load them with relative paths). \
        To reuse a reference file unchanged, write a line `=== COPY: engine.js ===` (or cairo.js) instead. \
        Use system fonts or fonts the reference uses. No other text.
        """
        let system = "You build ClipForge looks: self-contained web pages that draw narrated video shots frame by frame. Follow the contract exactly. "
            + "You have no tools: you can't read files, list folders or run anything. Everything you need is in the message (the brief, the style guide and the reference look). "
            + "Answer only with the files, each between a `=== FILE: name ===` line and an `=== END ===` line. Don't narrate what you're doing."
        let client = ModelClient(endpoint, step: step, timeout: 900)
        let fullPrompt = prompt
        let reply = try await ScriptShootout.limited(seconds: 900) {
            try await ScriptShootout.retrying {
                try await client.complete(system: system, messages: [ChatMessage(.user, fullPrompt)], maxTokens: 32_000, json: false)
            }
        }
        try? reply.write(to: log, atomically: true, encoding: .utf8)
        let files = parseFiles(reply)
        guard files.written["index.html"] != nil || files.written["look.json"] != nil || round != .build else {
            throw StudioError.failed("\(profile.name) didn't answer with the look's files")
        }
        let fm = FileManager.default
        for (name, body) in files.written where !name.contains("..") && !name.hasPrefix("/") && !name.hasPrefix("reference/") {
            let url = dir.appendingPathComponent(name)
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try body.write(to: url, atomically: true, encoding: .utf8)
        }
        for name in files.copied where ["engine.js", "cairo.js"].contains(name) {
            let to = dir.appendingPathComponent(name)
            try? fm.removeItem(at: to)
            try? fm.copyItem(at: dir.appendingPathComponent("reference/\(name)"), to: to)
        }
    }

    static func extraFiles(_ dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".js") }.sorted()
    }

    /// `=== FILE: x ===` … `=== END ===` blocks and `=== COPY: x ===` lines.
    static func parseFiles(_ reply: String) -> (written: [String: String], copied: [String]) {
        var written: [String: String] = [:], copied: [String] = []
        var current: String?, body: [String] = []
        for raw in reply.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("=== FILE:"), line.hasSuffix("===") {
                current = line.dropFirst(9).dropLast(3).trimmingCharacters(in: .whitespaces); body = []
            } else if line == "=== END ===", let name = current {
                var text = body.joined(separator: "\n")
                // Some models wrap each file in a code fence.
                if text.hasPrefix("```") { text = text.components(separatedBy: "\n").dropFirst().joined(separator: "\n") }
                if text.hasSuffix("```") { text = String(text.dropLast(3)) }
                written[name] = text; current = nil
            } else if current == nil, line.hasPrefix("=== COPY:"), line.hasSuffix("===") {
                copied.append(line.dropFirst(9).dropLast(3).trimmingCharacters(in: .whitespaces))
            } else if current != nil { body.append(raw) }
        }
        return (written, copied)
    }
}

extension Studio.Round: Equatable {
    static func == (a: Self, b: Self) -> Bool {
        switch (a, b) { case (.build, .build): true; default: false }
    }
}
