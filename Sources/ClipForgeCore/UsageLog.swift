import Foundation

/// Every AI call ClipForge makes: which step, which model, tokens and time.
/// Calls made for a video are written to its package (`usage.jsonl`) so each
/// video has its own breakdown; every call also goes to the app's own log.
public enum UsageLog {
    public struct Entry: Codable, Sendable {
        public var date: Date
        public var step: String
        public var model: String
        public var inputTokens: Int
        public var outputTokens: Int
        public var seconds: Double
        public var ok: Bool
        /// Claude Code runs report what they would cost at list price.
        public var costUSD: Double?

        public init(date: Date = Date(), step: String, model: String, inputTokens: Int = 0, outputTokens: Int = 0,
                    seconds: Double, ok: Bool, costUSD: Double? = nil) {
            self.date = date; self.step = step; self.model = model; self.inputTokens = inputTokens
            self.outputTokens = outputTokens; self.seconds = seconds; self.ok = ok; self.costUSD = costUSD
        }
    }

    /// Where the calls of one piece of work go. Before a video's package
    /// exists (writing its script), calls wait here and are written on `attach`.
    public final class Sink: @unchecked Sendable {
        private let lock = NSLock()
        private var url: URL?
        private var pending: [Entry] = []
        public init(project: URL? = nil) { url = project }

        func add(_ e: Entry) {
            lock.lock(); defer { lock.unlock() }
            if let url { UsageLog.append([e], to: url) } else { pending.append(e) }
        }

        public func attach(_ project: URL) {
            lock.lock(); defer { lock.unlock() }
            url = project
            if !pending.isEmpty { UsageLog.append(pending, to: project); pending = [] }
        }
    }

    @TaskLocal public static var sink: Sink?

    public static func record(_ e: Entry) {
        sink?.add(e)
        append([e], file: appLog)
    }

    public static var appLog: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ClipForge/usage.jsonl")
    }

    static func append(_ entries: [Entry], to project: URL) {
        append(entries, file: project.appendingPathComponent("usage.jsonl"))
    }

    private static func append(_ entries: [Entry], file: URL) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        var data = Data()
        for e in entries { if let d = try? enc.encode(e) { data.append(d); data.append(10) } }
        if !FileManager.default.fileExists(atPath: file.path) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: file.path, contents: nil)
        }
        guard let h = try? FileHandle(forWritingTo: file) else { return }
        defer { try? h.close() }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: data)
    }

    public static func entries(project: URL) -> [Entry] { entries(file: project.appendingPathComponent("usage.jsonl")) }

    public static func entries(file: URL) -> [Entry] {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return text.split(separator: "\n").compactMap { try? dec.decode(Entry.self, from: Data($0.utf8)) }
    }

    /// Totals for one step (or for everything, with step "All").
    public struct Total: Sendable, Identifiable {
        public var id: String { step }
        public var step: String
        public var calls = 0, failed = 0, inputTokens = 0, outputTokens = 0
        public var seconds = 0.0
        public var costUSD = 0.0
        public var models: Set<String> = []
        public var tokens: Int { inputTokens + outputTokens }
    }

    public static func totals(_ entries: [Entry]) -> [Total] {
        var by: [String: Total] = [:]
        var order: [String] = []
        for e in entries {
            if by[e.step] == nil { by[e.step] = Total(step: e.step); order.append(e.step) }
            by[e.step]!.calls += 1
            if !e.ok { by[e.step]!.failed += 1 }
            by[e.step]!.inputTokens += e.inputTokens
            by[e.step]!.outputTokens += e.outputTokens
            by[e.step]!.seconds += e.seconds
            by[e.step]!.costUSD += e.costUSD ?? 0
            by[e.step]!.models.insert(e.model)
        }
        return order.map { by[$0]! }
    }

    public static func describe(_ entries: [Entry]) -> String {
        guard !entries.isEmpty else { return "No AI calls recorded for this video yet." }
        var lines: [String] = []
        let all = totals(entries)
        for t in all {
            lines.append(String(format: "%@: %d call%@%@, %@ tokens (%@ in, %@ out), %.0f s%@ · %@", t.step, t.calls,
                                t.calls == 1 ? "" : "s", t.failed > 0 ? " (\(t.failed) failed)" : "",
                                fmt(t.tokens), fmt(t.inputTokens), fmt(t.outputTokens), t.seconds,
                                t.costUSD > 0 ? String(format: ", $%.2f at list price", t.costUSD) : "",
                                t.models.sorted().joined(separator: ", ")))
        }
        let calls = all.map(\.calls).reduce(0, +), tokens = all.map(\.tokens).reduce(0, +), secs = all.map(\.seconds).reduce(0, +)
        lines.append(String(format: "Total: %d calls, %@ tokens, %.0f s of waiting on models", calls, fmt(tokens), secs))
        return lines.joined(separator: "\n")
    }

    public static func fmt(_ n: Int) -> String { n >= 10_000 ? String(format: "%.1fk", Double(n) / 1000) : "\(n)" }
}
