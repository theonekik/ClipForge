import Foundation

/// Asks the model for a task, and when it is too slow, busy, or answers with
/// something unreadable, asks your next ready model. One slow or overloaded
/// provider then can't stop a step of the app.
public struct ModelChain: Sendable {
    public let profiles: [ModelProfile]

    public init(settings: AppSettings, task: ModelTask, also: [ModelTask] = []) {
        var out: [ModelProfile] = []
        func add(_ m: ModelProfile?) {
            guard let m, m.isReady, !out.contains(where: { $0.id == m.id && $0.model == m.model }) else { return }
            out.append(m)
        }
        add(settings.model(for: task))
        for t in also { add(settings.model(for: t)) }
        for m in settings.models where m.enabled && m.endpoint?.baseURL.host?.hasPrefix("127.") != true { add(m) }
        profiles = out
    }

    /// The first answer `parse` accepts, trying each model in turn for up to `seconds`.
    public func ask<T: Sendable>(step: String, system: String, prompt: String, maxTokens: Int = 2500, seconds: Double = 90,
                                 parse: @escaping @Sendable (String) -> T?) async throws -> T {
        var last: Error = ExplainerGenerator.Failure.noModel(step)
        var list = profiles
        if let first = profiles.first { list.insert(contentsOf: await ScriptShootout.alternates(of: first, count: 2), at: 1) }
        for p in list {
            guard let endpoint = p.endpoint else { continue }
            let client = ModelClient(endpoint, step: step)
            do {
                let reply = try await ScriptShootout.limited(seconds: seconds) {
                    try await ScriptShootout.retrying {
                        try await client.complete(system: system, messages: [ChatMessage(.user, prompt)], maxTokens: maxTokens)
                    }
                }
                if let value = parse(reply) { return value }
                last = ExplainerGenerator.Failure.invalid("\(p.name)'s answer couldn't be read")
            } catch is CancellationError { throw CancellationError() }
            catch { last = error }
        }
        throw last
    }
}
