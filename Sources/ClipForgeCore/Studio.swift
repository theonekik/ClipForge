import CoreGraphics
import ImageIO
import Foundation

/// Studio: Claude Code on this Mac turns a style from the skill libraries
/// (Lemo-Opuscar's styles, Muse, make-the-film, the Roblox, Minecraft and
/// cartoon short skills) into a new ClipForge look. A look is made once and
/// then used for any number of videos: the planning model fills each shot,
/// and ClipForge renders, mixes and checks as with the built-in looks.
public enum Studio {
    /// The skill repositories Studio reads.
    public static let repos: [(name: String, url: String)] = [
        ("lemo-opuscar", "https://github.com/lemomo-ai/lemo-opuscar"),
        ("muse-video-skills", "https://github.com/bungrahman/muse-video-skills"),
        ("make-the-film", "https://github.com/JamesDimachkie/make-the-film"),
        ("roblox-reels-skill", "https://github.com/playlikemen/roblox-reels-skill"),
        ("claude-shorts-skills", "https://github.com/fahniazz/claude-shorts-skills"),
        ("content-skills", "https://github.com/vyralcontent/content-skills"),
    ]

    public static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ClipForge/Studio")
    }
    public static var sources: URL { root.appendingPathComponent("sources") }

    public static var isSetUp: Bool {
        repos.allSatisfy { FileManager.default.fileExists(atPath: sources.appendingPathComponent($0.name).path) }
    }

    /// Downloads (or updates) the skill repositories with git.
    public static func setUp(status: @Sendable (String) async -> Void = { _ in }) async throws {
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        for r in repos {
            let dir = sources.appendingPathComponent(r.name)
            if FileManager.default.fileExists(atPath: dir.path) {
                await status("Updating \(r.name)")
                _ = try? await run("/usr/bin/git", ["-C", dir.path, "pull", "--ff-only", "--depth", "1"])
            } else {
                await status("Downloading \(r.name)")
                let out = try await run("/usr/bin/git", ["clone", "--depth", "1", r.url, dir.path])
                if out.status != 0 { throw StudioError.setup("\(r.name): \(out.text.suffix(300))") }
            }
        }
    }

    // MARK: Styles

    public struct Style: Identifiable, Hashable, Sendable {
        public var id: String            // "lemo/art-deco", "muse/storybook_2d_flat_video"
        public var name: String
        public var category: String
        public var summary: String
        public var source: String        // repository name
        public var guide: URL            // STYLE.md or SKILL.md
        public var folder: URL
        public var poster: URL?

        /// The shapes the original style was made for, from its guide: ["9:16"], ["16:9"] or both.
        /// (Every look Studio builds is checked in both shapes.) Read once, in `styles()`.
        public var madeFor: [String] = []

        public var isPrepared: Bool { PreparedStudioLook(rawValue: id) != nil }

        static func shapes(in guide: URL) -> [String] {
            guard let text = try? String(contentsOf: guide, encoding: .utf8).lowercased() else { return [] }
            let tall = ["9:16", "vertical", "shorts", "reels", "tiktok", "portrait"].contains { text.contains($0) }
            let wide = ["16:9", "landscape", "widescreen", "long-form", "long form"].contains { text.contains($0) }
            return (wide ? ["16:9"] : []) + (tall ? ["9:16"] : [])
        }
    }

    /// Every style Studio can make a look from.
    public static func styles() -> [Style] {
        var out: [Style] = []
        let fm = FileManager.default
        let lemo = sources.appendingPathComponent("lemo-opuscar/styles")
        for dir in (try? fm.contentsOfDirectory(at: lemo, includingPropertiesForKeys: nil)) ?? [] {
            guard !dir.lastPathComponent.hasPrefix("_"),
                  let data = try? Data(contentsOf: dir.appendingPathComponent("style.json")),
                  let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let poster = dir.appendingPathComponent("poster.jpg")
            out.append(Style(id: "lemo/\(dir.lastPathComponent)", name: j["en"] as? String ?? dir.lastPathComponent,
                             category: j["category_en"] as? String ?? "Lemo", summary: j["line"] as? String ?? "",
                             source: "lemo-opuscar", guide: dir.appendingPathComponent("STYLE.md"), folder: dir,
                             poster: fm.fileExists(atPath: poster.path) ? poster : nil))
        }
        // Skill folders from the other libraries (writing-only skills left out).
        for (repo, prefix) in [("muse-video-skills", "muse"), ("make-the-film", "film"), ("roblox-reels-skill", "reels"),
                               ("claude-shorts-skills", "shorts")] {
            let skills = sources.appendingPathComponent("\(repo)/skills")
            for dir in (try? fm.contentsOfDirectory(at: skills, includingPropertiesForKeys: nil)) ?? [] {
                let guide = dir.appendingPathComponent("SKILL.md")
                guard let text = try? String(contentsOf: guide, encoding: .utf8),
                      !["captions", "video_presenter_replacement"].contains(dir.lastPathComponent) else { continue }
                let id = "\(prefix)/\(dir.lastPathComponent)"
                if out.contains(where: { $0.id.hasSuffix("/" + dir.lastPathComponent) && $0.source != repo }) { continue }
                out.append(Style(id: id, name: frontMatter(text, "name").map(pretty) ?? pretty(dir.lastPathComponent),
                                 category: repo == "muse-video-skills" ? "Muse" : repo == "make-the-film" ? "Film" : "Shorts",
                                 summary: String((frontMatter(text, "description") ?? "").prefix(220)),
                                 source: repo, guide: guide, folder: dir, poster: nil))
            }
        }
        // The prepared recipes are bundled. They work even before the skill libraries are downloaded.
        for recipe in PreparedStudioLook.allCases where !out.contains(where: { $0.id == recipe.rawValue }) {
            let dir = lemo.appendingPathComponent(recipe.rawValue.split(separator: "/").last.map(String.init) ?? "")
            out.append(Style(id: recipe.rawValue, name: recipe.name, category: "Explainer", summary: recipe.summary,
                             source: "lemo-opuscar", guide: dir.appendingPathComponent("STYLE.md"), folder: dir, poster: nil))
        }
        out += StyleLibrary.importedStyles()
        let hidden = StyleLibrary.hidden()
        for i in out.indices {
            if let recipe = PreparedStudioLook(rawValue: out[i].id) {
                out[i].madeFor = ["16:9", "9:16"]
                out[i].poster = recipe.poster ?? out[i].poster
            } else {
                out[i].madeFor = Style.shapes(in: out[i].guide)
            }
            // A picture the skill ships anywhere in its folder, else a drawn sketch.
            if out[i].poster == nil { out[i].poster = StyleLibrary.poster(in: out[i].folder, anyPicture: true) ?? StylePosters.sketch(for: out[i].id) }
        }
        return out.filter { !hidden.contains($0.id) }.sorted { ($0.category, $0.name) < ($1.category, $1.name) }
    }

    public static func canPrepare(_ style: Style) -> Bool { style.isPrepared || StudioBuilder.available }

    /// A free look id for a style ("studio-art-deco", "studio-art-deco-2", …).
    public static func newLookID(for style: Style, taken: Set<String>) -> String {
        let base = "studio-" + (style.id.split(separator: "/").last.map(String.init) ?? "look")
            .lowercased().replacingOccurrences(of: "_", with: "-")
        var id = base, n = 2
        while taken.contains(id) || FileManager.default.fileExists(atPath: LookCatalog.userRoot.appendingPathComponent(id).path) {
            id = "\(base)-\(n)"; n += 1
        }
        return id
    }

    static func frontMatter(_ text: String, _ key: String) -> String? {
        guard text.hasPrefix("---") else { return nil }
        for line in text.components(separatedBy: "\n").dropFirst() {
            if line.hasPrefix("---") { break }
            if line.hasPrefix(key + ":") {
                return line.dropFirst(key.count + 1).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\"'")))
            }
        }
        return nil
    }

    static func pretty(_ s: String) -> String {
        let t = s.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: " video", with: "")
        return t.prefix(1).uppercased() + t.dropFirst()
    }

    // MARK: Making a look

    public enum StudioError: Error, CustomStringConvertible {
        case setup(String), noClaude, noBuilder, failed(String)
        public var description: String {
            switch self {
            case .setup(let s): "Couldn't download the skill libraries: \(s)"
            case .noClaude: "Claude Code isn't installed on this Mac (the `claude` command)."
            case .noBuilder: "Nothing can build a new style: sign in to Claude Code, Antigravity or Codex, or add a model in Settings → Models."
            case .failed(let s): "Studio couldn't finish the look: \(s)"
            }
        }
    }

    /// The `claude` command, if installed.
    public static var claudePath: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude", "\(home)/.claude/local/claude"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public struct Result: Sendable {
        public var lookID: String
        public var folder: URL
        public var stills: [URL]
        public var problems: [String]
    }

    /// Makes a look from `style` with Claude Code and checks it renders in
    /// both shapes. `sample` is a real video's film params to test with.
    /// Film params of a real video with only the look-neutral shot fields, to test a new look with.
    public static func neutralSample(_ params: [String: JSONValue]) -> [String: JSONValue] {
        var p = params
        if case .array(let shots)? = p["shots"] {
            p["shots"] = .array(shots.map { s in
                guard case .object(let o) = s else { return s }
                return .object(o.filter { ["start", "end", "text", "words", "chapter"].contains($0.key) })
            })
        }
        return p
    }

    public static func makeLook(style: Style, id: String, builtInLooks: URL, sample: [String: JSONValue],
                                model: String? = nil, settings: AppSettings = .load(),
                                destinationRoot: URL = LookCatalog.userRoot,
                                status: @escaping @Sendable (String) async -> Void = { _ in }) async throws -> Result {
        if let recipe = PreparedStudioLook(rawValue: style.id) {
            return try await prepare(recipe, style: style, id: id, builtInLooks: builtInLooks,
                                     sample: sample, destinationRoot: destinationRoot, status: status)
        }
        let builders = StudioBuilder.ordered(settings: settings, claudeModel: model)
        guard !builders.isEmpty else { throw StudioError.noBuilder }
        let dir = destinationRoot.appendingPathComponent(id)
        let fm = FileManager.default
        try fm.createDirectory(at: dir.appendingPathComponent("reference"), withIntermediateDirectories: true)
        // The reference look: a complete, working example of the contract.
        let ref = builtInLooks.appendingPathComponent("cutout-tale")
        for f in ["look.json", "index.html", "engine.js", "cairo.js"] {
            let to = dir.appendingPathComponent("reference/\(f)")
            try? fm.removeItem(at: to)
            try fm.copyItem(at: ref.appendingPathComponent(f), to: to)
        }
        try writeSamples(sample, to: dir)
        try brief(style: style, id: id).write(to: dir.appendingPathComponent("BRIEF.md"), atomically: true, encoding: .utf8)

        var failures: [String] = []
        for builder in builders {
            var problems: [String] = []
            do {
                for attempt in 1...2 {
                    await status(attempt == 1 ? "\(builder) is building the look" : "\(builder) is fixing: \(problems.prefix(2).joined(separator: "; "))")
                    try await round(builder, attempt == 1 ? .build : .fix(problems), dir: dir,
                                    addDirs: [style.folder, sources], step: "Studio look build", status: status)
                    await status("Checking the look in both shapes")
                    let check = try await Self.check(folder: dir, id: id)
                    problems = check.problems
                    if problems.isEmpty {
                        try? fm.removeItem(at: dir.appendingPathComponent("style"))
                        // The look's card picture in the app.
                        if let still = check.stills.first(where: { $0.lastPathComponent == "16x9-1.png" }) ?? check.stills.first {
                            let poster = dir.appendingPathComponent("poster.png")
                            try? fm.removeItem(at: poster); try? fm.copyItem(at: still, to: poster)
                        }
                        return Result(lookID: id, folder: dir, stills: check.stills, problems: [])
                    }
                }
                failures.append("\(builder): " + problems.prefix(3).joined(separator: "; "))
                await status("\(builder)'s look did not pass checks, trying the next builder")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Out of plan, signed out or failing: the next builder takes over.
                failures.append("\(builder): \(error)")
                await status("\(builder) couldn't build it, trying the next one")
            }
        }
        throw StudioError.failed(failures.joined(separator: "\n"))
    }

    private static func writeSamples(_ sample: [String: JSONValue], to dir: URL) throws {
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("reference"), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        for (name, aspect) in [("16x9", AspectPreset.landscape16x9), ("9x16", .portrait9x16)] {
            var p = sample
            let f = aspect.format(fps: 30)
            p["width"] = .number(Double(f.width)); p["height"] = .number(Double(f.height))
            p["orientation"] = .string(f.width > f.height ? "landscape" : "portrait")
            p["safeTop"] = .number(aspect.safeArea.top); p["safeBottom"] = .number(aspect.safeArea.bottom)
            try enc.encode(JSONValue.object(p)).write(to: dir.appendingPathComponent("reference/sample-params-\(name).json"))
        }
    }

    private static func prepare(_ recipe: PreparedStudioLook, style: Style, id: String, builtInLooks: URL,
                                sample: [String: JSONValue], destinationRoot: URL,
                                status: @escaping @Sendable (String) async -> Void) async throws -> Result {
        let fm = FileManager.default
        guard !id.isEmpty, id != ".", id != "..", !id.contains("/") else { throw StudioError.failed("Invalid look ID") }
        let folder = destinationRoot.appendingPathComponent(id)
        let stage = destinationRoot.appendingPathComponent(".prepare-\(UUID().uuidString)")
        guard !fm.fileExists(atPath: folder.path) else { throw StudioError.failed("A look with this ID already exists") }
        defer { try? fm.removeItem(at: stage) }
        await status("Preparing \(style.name) locally (no coding model)")
        try recipe.write(style: style, id: id, builtInLooks: builtInLooks, folder: stage)
        try writeSamples(sample, to: stage)
        await status("Checking the look in both shapes")
        let result = try await check(folder: stage, id: id)
        try Task.checkCancellation()
        guard result.problems.isEmpty else {
            return Result(lookID: id, folder: folder, stills: [], problems: result.problems)
        }
        guard let poster = result.stills.first(where: { $0.lastPathComponent == "16x9-1.png" }) else {
            throw StudioError.failed("No preview was rendered")
        }
        try fm.copyItem(at: poster, to: stage.appendingPathComponent("poster.png"))
        try fm.moveItem(at: stage, to: folder)
        return Result(lookID: id, folder: folder,
                      stills: result.stills.map { folder.appendingPathComponent("check").appendingPathComponent($0.lastPathComponent) },
                      problems: [])
    }

    /// Asks Claude Code to improve a look it made, from notes (what a person saw
    /// in a real video) plus whatever the check finds, then checks it again.
    public static func improve(id: String, notes: [String], model: String? = nil, settings: AppSettings = .load(),
                               status: @escaping @Sendable (String) async -> Void = { _ in }) async throws -> Result {
        let dir = LookCatalog.userRoot.appendingPathComponent(id)
        let before = try await check(folder: dir, id: id).problems
        let all = notes + before
        var failures: [String] = [], done = false
        for builder in StudioBuilder.ordered(settings: settings, claudeModel: model) {
            await status("\(builder) is improving the look")
            do { try await round(builder, .improve(all), dir: dir, addDirs: [sources], step: "Studio look polish", status: status); done = true; break }
            catch is CancellationError { throw CancellationError() }
            catch { failures.append("\(builder): \(error)") }
        }
        if !done { throw failures.isEmpty ? StudioError.noBuilder : StudioError.failed(failures.joined(separator: "\n")) }
        await status("Checking the look in both shapes")
        let c = try await check(folder: dir, id: id)
        if let still = c.stills.first(where: { $0.lastPathComponent == "16x9-1.png" }) {
            let poster = dir.appendingPathComponent("poster.png")
            try? FileManager.default.removeItem(at: poster); try? FileManager.default.copyItem(at: still, to: poster)
        }
        return Result(lookID: id, folder: dir, stills: c.stills, problems: c.problems)
    }

    /// Renders the look with its sample params in both shapes and lists what's wrong.
    @MainActor
    public static func check(folder: URL, id: String) async throws -> (stills: [URL], problems: [String]) {
        var problems: [String] = []
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("look.json")) else {
            return ([], ["look.json is missing"])
        }
        let look: Look
        do { look = try JSONDecoder().decode(Look.self, from: data) } catch { return ([], ["look.json doesn't decode: \(error)"]) }
        if look.id != id { problems.append("look.json id must be \"\(id)\"") }
        if look.kind != .film || look.page == nil { problems.append("look.json needs kind \"film\" and a page") }
        if (look.shotFields ?? [:]).isEmpty { problems.append("look.json needs shotFields describing what each shot's params mean") }
        guard let page = look.page else { return ([], problems) }
        let checkDir = folder.appendingPathComponent("check")
        try? FileManager.default.createDirectory(at: checkDir, withIntermediateDirectories: true)
        var stills: [URL] = []
        for (name, aspect) in [("16x9", AspectPreset.landscape16x9), ("9x16", .portrait9x16)] {
            guard let pdata = try? Data(contentsOf: folder.appendingPathComponent("reference/sample-params-\(name).json")),
                  let params = try? JSONSerialization.jsonObject(with: pdata) as? [String: Any],
                  let shots = params["shots"] as? [[String: Any]], !shots.isEmpty else {
                problems.append("\(name): missing or invalid sample params")
                continue
            }
            let format = aspect.format(fps: 30)
            let r = TemplateRenderer(format: format)
            let duration: Double
            do {
                duration = try await r.load(page: folder.appendingPathComponent(page), servedFrom: folder.deletingLastPathComponent().deletingLastPathComponent(),
                                            params: params, timeout: .seconds(30))
            } catch { problems.append("\(name): the page never became ready (\(error))"); continue }
            guard duration.isFinite, duration > 0 else {
                problems.append("\(name): invalid duration")
                continue
            }
            var blank = 0
            for (k, t) in [min(0.8, duration * 0.1), duration * 0.25, duration * 0.5, duration * 0.8].enumerated() {
                guard let image = try? await r.frame(at: t) else { problems.append("\(name): render(\(t)) failed"); continue }
                if Self.isFlat(image) { blank += 1 }
                if k > 0, Self.inkShare(image) < 0.04 {
                    problems.append("\(name) at \(String(format: "%.1f", t)) s: the frame is almost empty (under 4% drawn); the shot's subject should fill about half the frame")
                }
                let url = checkDir.appendingPathComponent("\(name)-\(k).png")
                Self.writePNG(image, to: url); stills.append(url)
                let boxes = (try? await r.texts(at: t)) ?? []
                if look.preparedRenderer == "board-v1", boxes.isEmpty {
                    problems.append("\(name) at \(String(format: "%.1f", t)) s: board has no visible text")
                }
                for box in boxes {
                    let x0 = (box["x0"] as? NSNumber)?.doubleValue ?? 0, x1 = (box["x1"] as? NSNumber)?.doubleValue ?? 0
                    let y0 = (box["y0"] as? NSNumber)?.doubleValue ?? 0, y1 = (box["y1"] as? NSNumber)?.doubleValue ?? 0
                    let top = look.preparedRenderer == "board-v1" ? Double(format.height) * aspect.safeArea.top : 0
                    let bottom = look.preparedRenderer == "board-v1" ? Double(format.height) * (1 - aspect.safeArea.bottom) : Double(format.height)
                    if x0 < -2 || y0 < top - 2 || x1 > Double(format.width) + 2 || y1 > bottom + 2 {
                        problems.append("\(name) at \(String(format: "%.1f", t)) s: text \"\(box["text"] ?? "")\" runs outside the safe text area")
                    }
                }
            }
            if blank >= (look.preparedRenderer == "board-v1" ? 1 : 2) { problems.append("\(name): frames are blank or one flat colour") }
            if (try? await r.events())?.isEmpty ?? true { problems.append("\(name): window.EV has no sound cues") }
        }
        return (stills, problems)
    }

    static func isFlat(_ image: CGImage) -> Bool {
        let w = 32, h = 32
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sum = 0.0, sq = 0.0
        for i in stride(from: 0, to: px.count, by: 4) {
            let l = 0.3 * Double(px[i]) + 0.59 * Double(px[i + 1]) + 0.11 * Double(px[i + 2])
            sum += l; sq += l * l
        }
        let n = Double(w * h), mean = sum / n
        return sq / n - mean * mean < 20
    }

    /// The share of the frame that differs clearly from its background colour.
    static func inkShare(_ image: CGImage) -> Double {
        let w = 64, h = 36
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 1 }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var counts: [Int: Int] = [:]
        for i in stride(from: 0, to: px.count, by: 4) {
            counts[(Int(px[i]) >> 4) << 8 | (Int(px[i + 1]) >> 4) << 4 | Int(px[i + 2]) >> 4, default: 0] += 1
        }
        guard let bg = counts.max(by: { $0.value < $1.value })?.key else { return 1 }
        let br = Double((bg >> 8) & 15) * 16 + 8, bgc = Double((bg >> 4) & 15) * 16 + 8, bb = Double(bg & 15) * 16 + 8
        var ink = 0
        for i in stride(from: 0, to: px.count, by: 4) {
            let d = abs(Double(px[i]) - br) + abs(Double(px[i + 1]) - bgc) + abs(Double(px[i + 2]) - bb)
            if d > 60 { ink += 1 }
        }
        return Double(ink) / Double(w * h)
    }

    static func writePNG(_ image: CGImage, to url: URL) {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }

    /// A short line for the Activity panel from one stream-json event.
    /// Claude Code's own failure (a usage limit, a sign-in problem) from its final result line.
    /// Records a Claude Code run's tokens, time and list-price cost from its result line.
    static func recordUsage(_ text: String, step: String) {
        for line in text.split(separator: "\n").reversed() {
            guard let j = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  j["type"] as? String == "result" else { continue }
            let u = j["usage"] as? [String: Any] ?? [:]
            let input = (u["input_tokens"] as? Int ?? 0) + (u["cache_read_input_tokens"] as? Int ?? 0)
                + (u["cache_creation_input_tokens"] as? Int ?? 0)
            UsageLog.record(.init(step: step, model: "Claude Code", inputTokens: input,
                                  outputTokens: u["output_tokens"] as? Int ?? 0,
                                  seconds: (j["duration_ms"] as? Double ?? 0) / 1000,
                                  ok: j["is_error"] as? Bool != true, costUSD: j["total_cost_usd"] as? Double))
            return
        }
    }

    static func claudeError(_ text: String) -> String? {
        for line in text.split(separator: "\n").reversed() {
            guard let j = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  j["type"] as? String == "result" else { continue }
            guard j["is_error"] as? Bool == true else { return nil }
            return "Claude Code: " + ((j["result"] as? String) ?? (j["api_error"] as? String) ?? "it stopped with an error")
        }
        return nil
    }

    static func streamStatus(_ line: String) -> String? {
        guard let data = line.data(using: .utf8), let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              j["type"] as? String == "assistant", let msg = j["message"] as? [String: Any],
              let content = msg["content"] as? [[String: Any]] else { return nil }
        for c in content {
            if c["type"] as? String == "tool_use", let name = c["name"] as? String {
                let input = c["input"] as? [String: Any]
                let path = (input?["file_path"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
                return "Claude Code: \(name) \(path)".trimmingCharacters(in: .whitespaces)
            }
            if c["type"] as? String == "text", let t = c["text"] as? String, !t.isEmpty {
                return "Claude Code: " + String(t.prefix(120)).replacingOccurrences(of: "\n", with: " ")
            }
        }
        return nil
    }

    // MARK: The brief

    static func brief(style: Style, id: String) -> String {
        """
        # Build a ClipForge look: \(style.name)

        You are making a **look** for ClipForge, a Mac app that makes narrated faceless videos (8–10 minute YouTube \
        videos in 16:9 and Shorts in 9:16). A look is a web page that draws any video's shots, frame by frame, in one \
        visual style. It is made once and reused for many videos, so it must handle any topic.

        ## The style

        Read the style guide: `\(style.guide.path)` (and anything it points to in `\(style.folder.path)`). \
        \(style.source == "lemo-opuscar" ? "Also skim `\(sources.path)/lemo-opuscar/TECHNIQUE.md` and `DIRECTOR.md` for craft; ignore their voice, music, mux and render-tool steps: ClipForge does those. You may reuse code from `\(sources.path)/lemo-opuscar/core/` and the style's `demo/` (copy the files you need into this folder)." : "Ignore any steps in it about voice, music, stock footage, AI video services or rendering tools: ClipForge does voice, captions, music and export. Take its visual language, characters, staging and pacing.") \
        The look must be recognisably this style, at the quality of a good YouTube channel.

        ## What ClipForge gives the page

        `window.__params` (set before your scripts run), exactly like `reference/sample-params-16x9.json` and \
        `reference/sample-params-9x16.json`:
        - `shots`: in order, each with `start`, `end` (seconds), `text` (the narration said in that shot), `words` \
        (`[{w, s, e}]` word timings), `chapter` (index), plus the fields **you** define in `look.json` `shotFields` \
        (a planning model fills them per shot from the narration).
        - The sample files have **no shot fields filled** (the planner fills them later): when a field is missing, \
        draw a sensible default from the shot's `text` and `words`, never a blank or broken frame.
        - `chapters` (`title`, `start`, `end`), `duration`, `width`, `height`, `orientation` (landscape|portrait), \
        `safeTop`, `safeBottom` (fractions of the height kept clear), `title`.

        ## What the page must provide (the contract)

        - `window.DUR = params.duration`; `window.render(t)` draws the frame at time `t` seconds; set `window.READY = true` \
        once fonts and assets are loaded and the first frame is drawn.
        - **Deterministic**: `render(t)` depends only on `t` and params (no Date, no Math.random without a fixed seed, no \
        accumulated state between calls; it is called out of order).
        - **Both shapes**: lay out from `innerWidth × innerHeight` (1920×1080 or 1080×1920). Portrait is not a crop: \
        stage it for a phone, with larger text.
        - **Leave the lower part for captions**: ClipForge draws word-by-word captions at about 82% of the height in \
        16:9 and 72% in 9:16. Keep text and faces out of that band.
        - `window.EV = [{t, sfx, gain}]`: sound cues in seconds; `sfx` one of pop, whoosh, tick, ding, thump, rise; \
        gain in dB around −15. A cue on most pop-ins and cuts, not every frame.
        - `window.TEXTS = (t) => [{text, x0, y0, x1, y1}]`: every text on screen at `t`, in pixels.
        - Everything local: no network, no CDN. Fonts as files in this folder (OFL fonts from the style's sources are fine).
        - Speed: a frame should draw in well under 100 ms; a 10-minute video has 18,000 frames.

        ## Making it engaging

        Each shot must **show what its line says** (people acting it out, a concrete object, a number that counts up), \
        with pop-ins (labels, numbers, speech bubbles, icons) that appear **on the word** they belong to (use `words`). \
        Vary staging and framing between shots, move the camera gently, change scene every few shots, and make the first \
        shot a hook. Recurring characters keep their identity (design a small cast the planner can name).

        Quality bar (ClipForge's check measures these):
        - **The frame is never mostly empty.** By 0.4 s into a shot its main subject fills roughly half the frame; \
        nothing waits on a blank background. Draw-on and build-up animations finish within the first second.
        - **Big and centred.** The subject sits in the middle 70% of the frame; the camera may drift, but never so far \
        that the subject leaves the centre or the frame crops it.
        - **One focus at a time.** At most one tool, hand or cursor on screen at once; no leftovers from the previous \
        shot (clear or transition between shots).
        - **Readable on a phone.** Labels at least 4% of the frame height in 16:9 and 3% in 9:16.

        ## look.json

        Write `look.json` like `reference/look.json` with: `"id": "\(id)"`, a `name` and one-line `summary`, \
        `"category": "Studio"`, `"kind": "film"`, `"mode": "studio"`, `"page": "index.html"`, both `defaultFormats`, \
        `shotSeconds` (landscape and portrait ranges), `captions`, `cutSound`, a `music` mood (warm, curious, upbeat, \
        tense or calm), `rules` (how the planner should use your fields to make every shot illustrate its line), and \
        `shotFields`: each field the planner fills, with its allowed values spelled out (the planner only sees this text).

        ## Working

        `reference/` holds a complete working look (Cutout tale: `index.html`, `engine.js`, `cairo.js`, `look.json`): \
        study how it reads params, lays out both shapes, times pop-ins to words and reports EV and TEXTS. Build yours \
        in this folder (`index.html`, `look.json`, any JS, fonts). Don't edit `reference/`. When done, ClipForge renders \
        the sample params in both shapes and checks readiness, blank frames, text inside the frame and sound cues; \
        stills land in `check/`.
        """
    }

    // MARK: Processes

    struct ProcessOutput: Sendable { var status: Int32; var text: String }

    static func run(_ path: String, _ args: [String], cwd: URL? = nil,
                    line: (@Sendable (String) async -> Void)? = nil) async throws -> ProcessOutput {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        if let cwd { p.currentDirectoryURL = cwd }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = (env["PATH"] ?? "") + ":/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin"
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe; p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let collected = Collected()
        let reader = Task.detached {
            var buffer = Data()
            for try await byte in pipe.fileHandleForReading.bytes {
                buffer.append(byte)
                if byte == 10 {
                    let s = String(decoding: buffer, as: UTF8.self)
                    await collected.append(s)
                    if let line { await line(s.trimmingCharacters(in: .newlines)) }
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            if !buffer.isEmpty { await collected.append(String(decoding: buffer, as: UTF8.self)) }
        }
        await withTaskCancellationHandler {
            while p.isRunning { try? await Task.sleep(for: .milliseconds(200)) }
        } onCancel: { p.terminate() }
        _ = try? await reader.value
        return ProcessOutput(status: p.terminationStatus, text: await collected.text)
    }

    actor Collected {
        var text = ""
        func append(_ s: String) { text += s }
    }
}
