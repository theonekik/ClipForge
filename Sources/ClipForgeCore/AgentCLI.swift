import Foundation

/// A coding-agent CLI the user is signed in to (Claude Code, Codex, Antigravity),
/// used as a model provider: their subscription answers, no API key needed.
/// Each request runs the CLI once in print mode, with tools off, in an empty folder.
public enum AgentCLI: String, Codable, CaseIterable, Sendable {
    case claude, codex, antigravity

    public var label: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        }
    }

    var executableNames: [String] {
        switch self {
        case .claude: ["claude"]
        case .codex: ["codex"]
        case .antigravity: ["agy"]
        }
    }

    /// Folders a signed-in CLI is usually installed in. Apps started from Finder
    /// don't get the shell's PATH, so look in the usual places.
    static var searchPaths: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin", "\(home)/.npm-global/bin", "/opt/homebrew/bin", "/usr/local/bin",
                "\(home)/.claude/local", "\(home)/.bun/bin", "\(home)/.volta/bin", "/usr/bin"]
    }

    /// The executable, if installed.
    public var path: String? {
        for dir in Self.searchPaths {
            for name in executableNames {
                let p = "\(dir)/\(name)"
                if FileManager.default.isExecutableFile(atPath: p) { return p }
            }
        }
        return nil
    }

    public var isInstalled: Bool { path != nil }

    /// Models the CLI offers. Claude Code takes aliases that follow the latest model.
    public func models() async -> [ModelClient.Offered] {
        switch self {
        case .claude:
            return ["sonnet", "opus", "fable", "haiku"].map { .init(id: $0, vision: false, visionKnown: true) }
        case .codex:
            // Codex keeps the models your plan offers in its cache.
            let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/models_cache.json")
            guard let data = try? Data(contentsOf: url),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = obj["models"] as? [[String: Any]] else { return [] }
            return list.compactMap { m in
                guard let slug = m["slug"] as? String, (m["visibility"] as? String) != "hide" else { return nil }
                return .init(id: slug, vision: false, visionKnown: true)
            }
        case .antigravity:
            guard let out = try? await run(arguments: ["models"], input: nil, timeout: 30) else { return [] }
            return out.split(separator: "\n").compactMap { line in
                let id = line.split(separator: "\t").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
                return id.isEmpty || id.hasPrefix("Fetching") ? nil : .init(id: id, vision: false, visionKnown: true)
            }
        }
    }

    /// A display name for a model id: "sonnet" → "Sonnet", "gpt-6-luna" → "GPT-6 Luna".
    public static func displayName(_ id: String) -> String {
        id.split(separator: "-").map { part in
            part.lowercased() == "gpt" ? "GPT" : part.prefix(1).uppercased() + part.dropFirst()
        }.joined(separator: " ").replacingOccurrences(of: "GPT ", with: "GPT-")
    }

    /// Asks once: `system` and `prompt` in, the answer's text out.
    public func complete(system: String, prompt: String, model: String, timeout: Double = 240) async throws -> (String, (Int, Int)) {
        switch self {
        case .claude:
            let out = try await run(arguments: ["-p", "--model", model, "--output-format", "json", "--tools", "",
                                                "--no-session-persistence", "--system-prompt", system],
                                    input: prompt, timeout: timeout)
            guard let obj = Self.lastJSON(out) else {
                throw ModelError.shape("Claude Code: \(out.prefix(300))")
            }
            if (obj["is_error"] as? Bool) == true { throw ModelError.shape("Claude Code: \(obj["result"] ?? out.prefix(300))") }
            let usage = obj["usage"] as? [String: Any]
            return (obj["result"] as? String ?? "", (usage?["input_tokens"] as? Int ?? 0, usage?["output_tokens"] as? Int ?? 0))
        case .codex:
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("clipforge-codex-\(UUID().uuidString).txt")
            defer { try? FileManager.default.removeItem(at: file) }
            let out = try await run(arguments: ["exec", "-m", model, "--skip-git-repo-check", "--ephemeral",
                                                "--sandbox", "read-only", "-o", file.path, "-"],
                                    input: system + "\n\n" + prompt, timeout: timeout)
            let answer = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            guard !answer.isEmpty else {
                let why = out.split(separator: "\n").last { $0.contains("ERROR") }.map(String.init) ?? String(out.suffix(300))
                throw ModelError.shape("Codex: \(why)")
            }
            return (answer, (0, 0))
        case .antigravity:
            let out = try await run(arguments: ["-p", system + "\n\n" + prompt, "--model", model, "--output-format", "json",
                                                "--mode", "plan", "--disable-slash-commands"],
                                    input: nil, timeout: timeout)
            guard let obj = Self.lastJSON(out) else {
                throw ModelError.shape("Antigravity: \(out.prefix(300))")
            }
            guard (obj["status"] as? String) == "SUCCESS", let text = obj["response"] as? String else {
                throw ModelError.shape("Antigravity: \(obj["error"] ?? obj["status"] ?? out.prefix(300))")
            }
            let usage = obj["usage"] as? [String: Any]
            return (text, (usage?["input_tokens"] as? Int ?? 0, usage?["output_tokens"] as? Int ?? 0))
        }
    }

    /// The result object: the whole output, or its last line that parses (warnings can come first).
    static func lastJSON(_ out: String) -> [String: Any]? {
        if let o = try? JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any] { return o }
        for line in out.split(separator: "\n").reversed() where line.hasPrefix("{") {
            if let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] { return o }
        }
        return nil
    }

    /// Runs the CLI in an empty scratch folder, `input` on stdin, and returns stdout and stderr together.
    func run(arguments: [String], input: String?, timeout: Double) async throws -> String {
        guard let path else { throw ModelError.shape("\(label) isn't installed") }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("clipforge-agent", isDirectory: true)
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.currentDirectoryURL = work
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = (Self.searchPaths + [(env["PATH"] ?? "")]).joined(separator: ":")
        process.environment = env
        let stdout = Pipe(), stdin = Pipe()
        process.standardOutput = stdout
        process.standardError = stdout
        process.standardInput = input == nil ? FileHandle.nullDevice : stdin
        try process.run()
        if let input {
            try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            try? stdin.fileHandleForWriting.close()
        }
        let reader = Task.detached { stdout.fileHandleForReading.readDataToEndOfFile() }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning {
            if Task.isCancelled || Date() > deadline { process.terminate(); break }
            try? await Task.sleep(for: .milliseconds(150))
        }
        let data = await reader.value
        try Task.checkCancellation()
        guard Date() <= deadline else { throw ModelError.shape("\(label) took longer than \(Int(timeout)) s") }
        return String(decoding: data, as: UTF8.self)
    }
}
