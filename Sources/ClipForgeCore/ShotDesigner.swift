import Foundation

/// Decides what each shot shows, from its own line of narration: the set,
/// characters and pop-ins of a film look, or the template and fields of a
/// templates look. Works through the planning model in batches, keeping the
/// story's characters consistent from batch to batch. Shots the model can't
/// fill keep what the filler gave them, so a design never blocks an export.
public struct ShotDesigner: Sendable {
    public struct Report: Sendable, CustomStringConvertible {
        public var designed = 0
        public var kept = 0
        public var model = ""
        public var notes: [String] = []
        public var description: String {
            "\(designed) shots designed by \(model)\(kept > 0 ? ", \(kept) kept as they were" : "")"
                + (notes.isEmpty ? "" : " (" + notes.joined(separator: "; ") + ")")
        }
    }

    public let look: Look
    public let templates: TemplateCatalog?
    public let profile: ModelProfile?
    /// Who takes over when the planning model is too slow or fails: your other
    /// ready providers, so one slow model can't stall the whole video.
    public let backups: [ModelProfile]
    public var batchSize = 18
    /// Longest wait for one batch before the next model takes over.
    public var batchSeconds = 90.0

    public init(look: Look, templates: TemplateCatalog?, settings: AppSettings) {
        self.look = look; self.templates = templates
        let first = settings.model(for: .planning)
        profile = first
        backups = look.preparedRenderer == "board-v1" ? [] : settings.models.filter { m in
            m.isReady && m.enabled && m.endpoint?.baseURL.host?.hasPrefix("127.") != true
                && !(m.id == first?.id && m.model == first?.model)
        }
    }

    /// Re-designs every shot (or only those in `only`).
    public func design(_ plan: inout FacelessPlan, title: String, only: Set<Int>? = nil,
                       status: @Sendable (String) async -> Void = { _ in }) async throws -> Report {
        guard let profile, profile.isReady, let endpoint = profile.endpoint else {
            if look.preparedRenderer == "board-v1" {
                let count = plan.shots.indices.filter { only?.contains($0) ?? true }.count
                await status("Using local board layouts (no planning model)")
                return Report(kept: count, model: "local board renderer", notes: ["No planning model available"])
            }
            throw ExplainerGenerator.Failure.noModel("scene planning")
        }
        var chain: [(name: String, client: ModelClient)] = [(profile.name, ModelClient(endpoint, step: "Shot design"))]
        // Stand-ins from the same provider (same key, often the fastest way out), then your other providers.
        if look.preparedRenderer != "board-v1" {
            for b in await ScriptShootout.alternates(of: profile, count: 2) + backups {
                if let e = b.endpoint { chain.append((b.name, ModelClient(e, step: "Shot design"))) }
            }
        }
        var current = 0
        var report = Report(model: profile.name)
        let timings = plan.timings()
        let map = plan.chapterOfParagraph
        let indices = plan.shots.indices.filter { only?.contains($0) ?? true }
        var castNotes: [String: String] = [:]   // who → what they stand for, so later batches reuse them
        var start = 0
        let boardDeadline = Date().addingTimeInterval(30)
        while start < indices.count {
            let size = look.preparedRenderer == "board-v1" ? min(max(batchSize, 1), 4) : max(batchSize, 1)
            let batch = Array(indices[start..<min(indices.count, start + size)])
            start += size
            await status("Designing shots \(batch.first! + 1)–\(batch.last! + 1) of \(plan.shots.count)")
            var lines: [String] = []
            for i in batch {
                let words = plan.words(of: i)
                if look.preparedRenderer == "board-v1" {
                    lines.append("\(i + 1). " + words.map(\.text).joined(separator: " "))
                    continue
                }
                let p = words.first?.paragraph ?? 0
                let chapter = p < map.count && map[p] < plan.chapters.count ? plan.chapters[map[p]].title : ""
                lines.append(String(format: "%d. [%.1fs, chapter: %@] %@", i + 1, timings[i].end - timings[i].start,
                                    chapter, words.map(\.text).joined(separator: " ")))
            }
            // Neighbouring lines for context, not to design.
            let before = batch.first! > 0 ? plan.words(of: batch.first! - 1).map(\.text).joined(separator: " ") : ""
            let user = look.preparedRenderer == "board-v1" ? lines.joined(separator: "\n") : """
            Video: \(title)
            \(castNotes.isEmpty ? "" : "Characters so far (keep using them for the same people): " + castNotes.map { "\($0.key) = \($0.value)" }.sorted().joined(separator: "; ") + "\n")\(before.isEmpty ? "" : "The line before: \(before)\n")
            Shots to design (number. [length, chapter] narration):
            \(lines.joined(separator: "\n"))
            """
            var reply: [Int: [String: JSONValue]]?
            let system = systemPrompt(first: batch.first == 0), count = batch.count
            let seconds = look.preparedRenderer == "board-v1" ? min(batchSeconds, 8, max(0, boardDeadline.timeIntervalSinceNow)) : batchSeconds
            if seconds <= 0 {
                report.kept += indices.count - (start - batch.count)
                report.notes.append("Remaining shots use local board layouts")
                await status("Planning time limit reached; using local board layouts")
                break
            }
            while reply == nil, current < chain.count {
                let client = chain[current].client
                var why = ""
                do {
                    reply = try await ScriptShootout.limited(seconds: seconds) {
                        try await ScriptShootout.retrying { try await ask(client, system: system, user: user, count: count) }
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { why = String(describing: error).prefix(160).description }
                if reply == nil, current + 1 < chain.count {
                    // Too slow or failed: the next model takes over for the rest of the video.
                    report.notes.append("\(chain[current].name): \(why); \(chain[current + 1].name) took over")
                    await status("\(chain[current].name) couldn't design the shots, so \(chain[current + 1].name) is taking over")
                    current += 1
                    report.model = chain[current].name
                } else if reply == nil { report.notes.append("\(chain[current].name): \(why)"); break }
            }
            try Task.checkCancellation()
            guard var designed = reply else {
                report.kept += batch.count
                report.notes.append("shots \(batch.first! + 1)–\(batch.last! + 1): no usable reply")
                if look.preparedRenderer == "board-v1" {
                    report.kept += indices.count - start
                    report.notes.append("Remaining shots use local board layouts")
                    await status("Planning model unavailable; using local board layouts")
                    break
                }
                continue
            }
            // Smaller models sometimes slip a line and design shot n from line
            // n−1. The pop-ins say which line they meant: re-align when most
            // of them fit a neighbouring shot better.
            let shift = Self.bestShift(designed, plan: plan, batch: batch)
            if shift != 0 {
                var moved: [Int: [String: JSONValue]] = [:]
                for (n, f) in designed { moved[n - shift] = f }
                designed = moved
                report.notes.append("shots \(batch.first! + 1)–\(batch.last! + 1): re-aligned by \(shift)")
            }
            for i in batch {
                guard let fields = designed[i + 1], let cleaned = validate(fields) else { report.kept += 1; continue }
                if look.kind == .templates {
                    plan.shots[i].template = cleaned.template
                    plan.shots[i].params = cleaned.params
                } else {
                    var p = cleaned.params
                    if look.preparedRenderer == "board-v1" {
                        Self.groundBoard(&p, narration: plan.words(of: i).map(\.text).joined(separator: " "))
                    }
                    p["overlays"] = p["overlays"].map { Self.pinWords($0, said: plan.words(of: i).map(\.text)) }
                    p["text"] = plan.shots[i].params["text"]
                    plan.shots[i].params = p
                }
                report.designed += 1
                if case .array(let cast)? = cleaned.params["cast"] {
                    for member in cast {
                        if case .object(let o) = member, let who = o["who"]?.string, castNotes[who] == nil,
                           let role = o["role"]?.string { castNotes[who] = role }
                    }
                }
            }
        }
        return report
    }

    // Small models sometimes echo prompt metadata or borrow text from adjacent shots.
    static func groundBoard(_ params: inout [String: JSONValue], narration: String) {
        func tokens(_ text: String) -> [Substring] {
            text.lowercased().split { !$0.isLetter && !$0.isNumber }
        }
        let source = tokens(narration)
        func grounded(_ value: JSONValue) -> Bool {
            guard let text = value.string else { return false }
            let phrase = tokens(text)
            return !phrase.isEmpty && source.contains(phrase)
        }
        if let title = params["headline"], !grounded(title) { params["headline"] = nil }
        if case .array(let items)? = params["items"], !items.allSatisfy(grounded) {
            params["items"] = nil
        }
        // Let the renderer extract the complete number, including units, from narration.
        params["value"] = nil
    }

    // MARK: Prompt

    func systemPrompt(first: Bool) -> String {
        if look.preparedRenderer == "board-v1" {
            if profile?.needsKey == false && profile?.kind == .openAICompatible {
                return """
                Pick one icon for each numbered sentence. Choose from clock, money, person, book, brain, shield, computer, growth, network, bulb, globe, heart, question, cat, phone.
                Reply only with JSON like {"shots":[{"n":1,"icon":"cat"},{"n":2,"icon":"clock"}]}. Include every sentence number exactly once.
                """
            }
            return """
            Choose a simple board illustration for each numbered narration line.
            Reply only with JSON: {"shots":[{"n":1,"headline":"short phrase","layout":"idea","icon":"clock"}]}.
            Copy the headline and each item verbatim from that line. Keep the headline under 8 words. If it describes a process, comparison, or list, set layout to process, compare, or list and give 2–4 short items.
            For idea layout, choose an icon: clock, money, person, book, brain, shield, computer, growth, network, bulb, globe, heart, question, cat, phone.
            One entry per numbered line. No code, markdown, or character descriptions.
            """
        }
        let fields: String
        if look.kind == .templates, let templates {
            let allowed = look.templates ?? templates.sceneManifests.map(\.id)
            fields = allowed.compactMap { templates.manifest($0) }.map { m in
                "- \"\(m.id)\": \(m.summary) Fields: " + m.fields.map { f in
                    "\"\(f.key)\" (\(f.kind == .lines ? "list of strings" : f.kind == .number ? "number" : "text")\(f.help.map { ", \($0)" } ?? ""))"
                }.joined(separator: ", ")
            }.joined(separator: "\n")
        } else {
            fields = (look.shotFields ?? [:]).sorted { $0.key < $1.key }.map { "- \"\($0.key)\": \($0.value)" }.joined(separator: "\n")
        }
        let shape = look.kind == .templates
            ? #"{"shots": [{"n": 1, "template": "…", "fields": {…}}, …]}"#
            : #"{"shots": [{"n": 1, …fields…}, …]}"#
        return """
        You are the director of a faceless narrated video in the look "\(look.name)": \(look.summary)
        For every numbered shot, decide what is on screen while that line is spoken.
        \(look.kind == .templates ? "Each shot uses one of these templates:" : "Each shot has these fields:")
        \(fields)
        Rules:
        \(look.rules.map { "- \($0)" }.joined(separator: "\n"))
        - Show the meaning of the line, not its words: the captions already show the words.
        - Text on screen is short and in plain words, never a copy of the narration.
        \(look.kind == .film ? "- For each character, add \"role\": who they are in this story, in 2–4 words." : "")
        \(first ? "- Shot 1 is the hook. Make it the most striking picture of the video." : "")
        Reply with JSON only, one entry per shot number, in this shape: \(shape)
        """
    }

    /// Asks once, repairs once; returns fields by shot number.
    func ask(_ client: ModelClient, system: String, user: String, count: Int) async throws -> [Int: [String: JSONValue]] {
        var messages = [ChatMessage(.user, user)]
        for attempt in 0..<2 {
            let reply = try await client.complete(system: system, messages: messages, maxTokens: look.preparedRenderer == "board-v1" ? 300 + count * 140 : 900 + count * 260)
            if let parsed = Self.parse(reply), parsed.count >= max(1, count / 2) { return parsed }
            guard attempt == 0 else { break }
            messages += [ChatMessage(.assistant, reply),
                         ChatMessage(.user, "That wasn't usable. Reply again with only the JSON object {\"shots\": [ … ]}, one entry for each of the \(count) shots.")]
        }
        throw ExplainerGenerator.Failure.invalid("no shot designs in the reply")
    }

    static func parse(_ reply: String) -> [Int: [String: JSONValue]]? {
        guard let json = extractJSONObject(reply), let data = json.data(using: .utf8),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data),
              case .object(let root) = value, case .array(let shots)? = root["shots"] else { return nil }
        var out: [Int: [String: JSONValue]] = [:]
        for s in shots {
            guard case .object(var o) = s, let n = o["n"]?.number ?? o["id"]?.number ?? o["shot"]?.number,
                  let index = Int(exactly: n), index > 0, index < Int.max else { continue }
            o["n"] = nil; o["id"] = nil; o["shot"] = nil
            out[index] = o
        }
        return out
    }

    /// Points each pop-in at a word said in its shot: the one it names, else
    /// the said word sharing most with its text, else none (it pops early).
    static func pinWords(_ overlays: JSONValue, said: [String]) -> JSONValue {
        guard case .array(let list) = overlays else { return overlays }
        let clean = said.map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }
        return .array(list.map { o in
            guard case .object(var d) = o else { return o }
            let w = d["word"]?.string?.lowercased() ?? ""
            if !w.isEmpty, clean.contains(where: { $0 == w || $0.hasPrefix(w) }) { return o }
            let text = (d["text"]?.string ?? d["value"]?.string ?? d["value"]?.number.map { String(format: "%g", $0) } ?? "").lowercased()
            let tokens = text.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 2 }
            if let hit = clean.first(where: { c in c.count > 2 && tokens.contains { $0.hasPrefix(c.prefix(4)) || c.hasPrefix($0.prefix(4)) } }) {
                d["word"] = .string(hit)
            } else { d["word"] = nil }
            return .object(d)
        })
    }

    /// The offset (−1, 0 or +1) at which the designs' pop-in words are
    /// actually said: design n belongs to shot n + shift.
    static func bestShift(_ designed: [Int: [String: JSONValue]], plan: FacelessPlan, batch: [Int]) -> Int {
        func said(_ i: Int) -> Set<String> {
            guard i >= 0, i < plan.shots.count else { return [] }
            return Set(plan.words(of: i).map { $0.text.lowercased().trimmingCharacters(in: .punctuationCharacters) })
        }
        func score(_ shift: Int) -> Int {
            var hits = 0
            for (n, f) in designed {
                guard case .array(let ovs)? = f["overlays"] else { continue }
                let words = said(n - 1 + shift)
                for o in ovs {
                    if case .object(let d) = o, let w = d["word"]?.string?.lowercased(), !w.isEmpty,
                       words.contains(where: { $0 == w || $0.hasPrefix(w) }) { hits += 1 }
                }
            }
            return hits
        }
        let base = score(0)
        let best = [-1, 1].map { ($0, score($0)) }.max { $0.1 < $1.1 }!
        // Only when clearly better: at least half again as many hits, and three more.
        return best.1 >= base + 3 && Double(best.1) >= Double(base) * 1.5 ? -best.0 : 0
    }

    /// Keeps only what the look understands.
    func validate(_ fields: [String: JSONValue]) -> (template: String?, params: [String: JSONValue])? {
        if look.kind == .templates {
            guard let id = fields["template"]?.string, let templates, let manifest = templates.manifest(id),
                  (look.templates ?? [id]).contains(id) else { return nil }
            var params: [String: JSONValue] = [:]
            let given: [String: JSONValue]
            if case .object(let f)? = fields["fields"] { given = f } else { given = fields }
            for field in manifest.fields {
                guard let v = given[field.key] else { continue }
                switch field.kind {
                case .number: if let n = v.number { params[field.key] = .number(n) } else if let s = v.string, let n = Double(s) { params[field.key] = .number(n) }
                case .lines: if case .array(let a) = v { params[field.key] = .array(a.filter { $0.string != nil }) }
                case .text, .longText: if let s = v.string { params[field.key] = .string(s) }
                }
            }
            return params.isEmpty ? nil : (id, params)
        }
        let known = Set((look.shotFields ?? [:]).keys)
        var params = fields.filter { known.contains($0.key) }
        if look.preparedRenderer == "board-v1" {
            for key in ["headline", "layout", "icon"] where params[key]?.string == nil { params[key] = nil }
            if case .array(let items)? = params["items"] {
                params["items"] = .array(Array(items.filter { $0.string != nil }.prefix(4)))
            } else { params["items"] = nil }
            if params["value"]?.string == nil && params["value"]?.number == nil { params["value"] = nil }
        }
        return params.isEmpty ? nil : (nil, params)
    }
}
