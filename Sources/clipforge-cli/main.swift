// clipforge: headless access to the same core the app uses.
//
//   clipforge sample  <project.clipforge> [--voice engine:voice]   e.g. fish:kik-voice, edge, gemini:Puck
//   clipforge narrate <project.clipforge> [--voice engine:voice] [--force]
//   clipforge review  <project.clipforge> [--aspect 9:16] [--model id[@model]]   vision review of each scene's frame
//   clipforge create  <project.clipforge> --skill explainer --idea "…" [--seconds 60] [--aspect 9:16]
//   clipforge import-video <project.clipforge> <video> [--aspect 9:16] [--speaker "Name"]
//   clipforge th-still <project.clipforge> <seconds>                  composited talking-head frame
//   clipforge engines | models                                         what Settings has configured
//   clipforge stills  <project.clipforge> [--aspect 9:16]   (one PNG per scene, mid-scene)
//   clipforge export  <project.clipforge> [--aspect 9:16]          faceless: every format unless --aspect
//   clipforge looks                                                    installed faceless looks
//   clipforge faceless <project.clipforge> <script.txt> --look id [--formats 16:9,9:16]
//            [--voice engine:voice] [--captions pop|clean|off] [--music file] [--motion corporate]
//            new faceless project: chapters, voice track, shots, designed by the planning model (--no-design to skip)
//   clipforge design <project.clipforge> [--shots 3,4,9]              re-design shots with the planning model
import AVFoundation
import ClipForgeCore
import Foundation

let args = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
// Allow isolated CLI runs against a local server without editing saved providers.
let settings: AppSettings = {
    var settings = AppSettings.load()
    let env = ProcessInfo.processInfo.environment
    if let model = env["CLIPFORGE_LOCAL_MODEL"], !model.isEmpty,
       let port = UInt16(env["CLIPFORGE_LOCAL_PORT"] ?? "8080"), port > 0 {
        let local = ModelProfile(id: "local-test", name: "Local", baseURL: "http://127.0.0.1:\(port)/v1",
                                 model: model, vision: false, needsKey: false)
        settings.models = [local]
        settings.taskModels = ["planning": local.id, "writing": local.id]
    }
    return settings
}()
func parseVoice(_ v: String) -> VoiceChoice {
    let parts = v.split(separator: ":", maxSplits: 1).map(String.init)
    return VoiceChoice(engine: parts[0], voice: parts.count > 1 ? parts[1] : nil)
}
if args.first == "engines" {
    for e in settings.speechEngines {
        print("\(e.id.padding(toLength: 12, withPad: " ", startingAt: 0)) \(e.isReady ? "ready " : (e.enabled ? "no key" : "off   ")) \(e.kind.label) · \(e.defaultVoice ?? "-")")
    }
    print("fallbacks: \(settings.speechFallbacks.joined(separator: " → "))")
    exit(0)
}
if args.first == "seed", args.count >= 3 {
    // seed <app>/Contents/Resources <folder>: what a new Mac gets on first launch.
    Seeder.run(bundleResources: URL(fileURLWithPath: args[1]), into: URL(fileURLWithPath: args[2]))
    print("seeded \(args[2])"); exit(0)
}
if args.first == "first-run" {
    let s = AppSettings.firstRun
    for t in ModelTask.allCases { print("\(t.label): \(s.taskModels[t.rawValue] ?? "-")") }
    exit(0)
}
if args.first == "models" {
    for m in settings.models {
        print("\(m.id.padding(toLength: 24, withPad: " ", startingAt: 0)) \(m.isReady ? "ready " : (m.enabled ? "no key" : "off   ")) \(m.vision ? "vision" : "text  ") \(m.model)")
    }
    for t in ModelTask.allCases { print("\(t.label): \(settings.taskModels[t.rawValue] ?? "-")") }
    exit(0)
}
if args.first == "look-stills" {
    // clipforge look-stills <look> <params.json> <out-prefix> [--aspect 9:16] t1 t2 …
    // QC contact frames of a film look from hand-written params.
    guard args.count >= 5, let root = LookCatalog.locateRoot() else { print("usage: look-stills <look> <params.json> <out-prefix> [--aspect 9:16] t…"); exit(2) }
    let looks = LookCatalog(root: root)
    guard let look = looks.look(args[1]), let page = look.page else { print("unknown film look"); exit(2) }
    let params = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[2]))) as? [String: Any] ?? [:]
    let aspect = option("--aspect").flatMap { a in AspectPreset.allCases.first { $0.shortLabel == a } } ?? .landscape16x9
    let times = args.dropFirst(4).compactMap(Double.init)
    let prefix = args[3]
    Spike.run {
        let format = aspect.format(fps: 30)
        var p = params
        p["width"] = format.width; p["height"] = format.height
        let r = TemplateRenderer(format: format)
        _ = try await r.load(page: looks.folder(look.id).appendingPathComponent(page), servedFrom: looks.servedRoot(look.id), params: p)
        for t in times {
            let image = try await r.frame(at: t)
            let url = URL(fileURLWithPath: "\(prefix)-\(String(format: "%05.2f", t)).png")
            Spike.writePNG(image, to: url)
            print(url.path)
            for box in try await r.texts(at: t) { print("   ", box) }
        }
        let ev = try await r.events()
        print("events: \(ev.count)")
    }
    exit(0)
}
if args.first == "looks" {
    guard let root = LookCatalog.locateRoot() else { print("no Looks folder"); exit(1) }
    for l in LookCatalog(root: root).looks {
        print("\(l.id.padding(toLength: 16, withPad: " ", startingAt: 0)) \(l.mode.rawValue.padding(toLength: 7, withPad: " ", startingAt: 0)) \(l.kind.rawValue.padding(toLength: 10, withPad: " ", startingAt: 0)) \(l.name): \(l.summary)")
    }
    exit(0)
}
if args.first == "studio-styles" {
    for st in Studio.styles() { print("\(st.id.padding(toLength: 40, withPad: " ", startingAt: 0)) \(st.category): \(st.name)") }
    print("\(Studio.styles().count) styles\(Studio.isSetUp ? "" : " (run studio-setup first)")")
    exit(0)
}
if args.first == "studio-builders" {
    // Who would build a new Studio look, in the order they're tried.
    for (i, b) in StudioBuilder.ordered(settings: .load()).enumerated() { print("\(i + 1). \(b)") }
    exit(0)
}
if args.first == "studio-improve" {
    // studio-improve <look id> "note" "note" …
    guard args.count >= 2 else { print("usage: studio-improve <look id> [notes…]"); exit(2) }
    Spike.run {
        let t0 = Date()
        let r = try await Studio.improve(id: args[1], notes: Array(args.dropFirst(2))) { print("  \($0)") }
        print(String(format: "improved %@ in %.0f s", r.lookID, Date().timeIntervalSince(t0)))
        for p in r.problems { print("  problem: \(p)") }
    }
    exit(0)
}
if args.first == "list-models" {
    // list-models <profile id>: the models that provider offers.
    guard args.count >= 2, let endpoint = settings.model(args[1])?.endpoint else { print("usage: list-models <profile id>"); exit(2) }
    Spike.run {
        let all = try await ModelClient(endpoint).availableModels()
        for m in all where m.vision || args.contains("--all") {
            print(m.id + (m.vision ? (m.visionKnown ? "  [vision]" : "  [vision, by name]") : ""))
        }
        print("\(all.filter(\.vision).count) vision models of \(all.count)")
    }
    exit(0)
}
if args.first == "cleanup" {
    // clipforge cleanup [--dry-run] [extra project…]: removes files ClipForge can make again.
    let extra = args.dropFirst(1).filter { !$0.hasPrefix("--") }.map { URL(fileURLWithPath: $0) }
    let items = Cleanup.find(projects: Cleanup.projects(extra: extra))
    for kind in Cleanup.Item.Kind.allCases {
        let these = items.filter { $0.kind == kind }
        guard !these.isEmpty else { continue }
        print("\(kind.rawValue): \(Cleanup.format(these.map(\.bytes).reduce(0, +))) in \(these.count) item(s)")
    }
    if args.contains("--dry-run") {
        print("would free \(Cleanup.format(items.map(\.bytes).reduce(0, +)))")
    } else {
        print("freed \(Cleanup.format(Cleanup.remove(items)))")
    }
    exit(0)
}
if args.first == "style-previews" {
    // Draws preview sketches for styles that ship no picture.
    Spike.run {
        let made = await StylePosters.makeMissing(settings: settings) { print($0) }
        print("made \(made)")
    }
}
if args.first == "voices", args.count >= 2 {
    // voices <engine id>: what the voice picker lists for that engine.
    Spike.run {
        guard let e = AppSettings.load().engine(args[1]) else { print("no engine \(args[1])"); return }
        let list = await SpeechSynthesizer(engine: e).voiceOptions()
        print("\(list.count) voices")
        for v in list.prefix(12) { print("  [\(v.group)] \(v.name) · \(v.detail)") }
    }
    exit(0)
}
if args.first == "shootout", args.count >= 2 {
    // shootout "<idea>" [--minutes 9]: models pitch and score each other.
    Spike.run {
        let settings = AppSettings.load()
        let s = ScriptShootout(settings: settings)
        let who = await s.contenders()
        print("contenders: " + who.map(\.name).joined(separator: ", "))
        let t0 = Date()
        let pitches = try await s.run(.init(idea: args[1], minutes: option("--minutes").flatMap(Double.init) ?? 1), profiles: who) { print("  \($0)") }
        for p in pitches {
            print(String(format: "\n%.1f  %@  [%@]  hook %.0f · retention %.0f · clarity %.0f · accuracy %.0f", p.score.total, p.title, p.modelName,
                         p.score.hook, p.score.retention, p.score.clarity, p.score.accuracy))
            print("   " + p.hook.prefix(160))
            for n in p.notes { print("   - " + n) }
        }
        print(String(format: "\n%.0f s", Date().timeIntervalSince(t0)))
        // --write: write the full script from the winner, as the app does after Continue.
        if args.contains("--write"), let top = pitches.first {
            let minutes = option("--minutes").flatMap(Double.init) ?? 1
            let t1 = Date()
            let ordered = pitches.compactMap { p in who.first { ScriptShootout.key($0) == p.profileID } }
            let made = try await ScriptWriter.write(.init(idea: args[1], minutes: minutes, wordsPerMinute: 152),
                                                    writers: ScriptWriter.writers(preferred: ordered, settings: settings),
                                                    outline: .init(title: top.title, chapters: top.chapters), hook: top.hook) { print("  \($0)") }
            print(String(format: "\nscript by %@: %d words (aim %d) in %.0f s", made.writer, ScriptWriter.wordCount(made.script),
                         Int(minutes * 165), Date().timeIntervalSince(t1)))
            print("ends: …" + made.script.suffix(220))
        }
    }
    exit(0)
}
if args.first == "import-style" {
    // import-style <zip or folder> …: adds the style skills in them to Studio.
    for path in args.dropFirst() {
        do { print(try StyleLibrary.importStyles(from: URL(fileURLWithPath: path)).description) }
        catch { print("\(path): \(error)") }
    }
    exit(0)
}
if args.first == "studio-setup" {
    Spike.run { try await Studio.setUp { print($0) }; print("ready: \(Studio.styles().count) styles") }
    exit(0)
}
guard args.count >= 2 else {
    print("usage: clipforge sample|narrate|stills|export <project.clipforge> [--aspect 16:9|9:16|1:1|4:5] [--voice title]")
    exit(2)
}
let command = args[0]
let package = ProjectPackage(url: URL(fileURLWithPath: args[1]))
let aspect = option("--aspect").flatMap { a in AspectPreset.allCases.first { $0.shortLabel == a } }

if command == "usage" {
    // usage <project>: the AI calls made for this video, by step.
    print(UsageLog.describe(UsageLog.entries(project: package.url)))
    exit(0)
}
Spike.run { try await UsageLog.$sink.withValue(UsageLog.Sink(project: package.url)) {
    guard let root = TemplateCatalog.locateRoot() else { throw CocoaError(.fileNoSuchFile) }
    let catalog = try TemplateCatalog(root: root)
    let skills = SkillCatalog(root: SkillCatalog.locateRoot() ?? root)
    switch command {
    case "create":
        guard let skill = option("--skill").flatMap(skills.skill), let idea = option("--idea") else {
            print("create needs --skill (\(skills.skills.filter(\.isReady).map(\.id).joined(separator: ", "))) and --idea"); return
        }
        let t0 = Date()
        var project = try await ExplainerGenerator(catalog: catalog, settings: settings).generate(
            .init(skill: skill, idea: idea, targetSeconds: Int(option("--seconds") ?? "") ?? 45,
                  aspect: aspect ?? skill.defaultAspect, voice: option("--voice").map(parseVoice) ?? VoiceChoice(engine: "edge"))
        ) { print("  \($0)…") }
        if project.title.isEmpty { project.title = package.url.deletingPathExtension().lastPathComponent }
        _ = try ProjectPackage.create(at: package.url, project: project)
        print(String(format: "created \"%@\" in %.1f s:", project.title, Date().timeIntervalSince(t0)))
        for (i, s) in project.scenes.enumerated() {
            let fields = s.params.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.string ?? $0.value.lines?.joined(separator: "|") ?? $0.value.number.map { String($0) } ?? "")" }
            print("  \(i + 1). [\(s.template)] \(fields.joined(separator: "  "))\n     “\(s.script)”")
        }

    case "import-video":
        guard args.count >= 3 else { print("import-video <project> <video>"); return }
        let video = URL(fileURLWithPath: args[2])
        try? FileManager.default.removeItem(at: package.url)
        try package.ensureFolders()
        let t0 = Date()
        var footage = try await TalkingHead.importFootage(video, into: package)
        print(String(format: "imported %@: %.1f s, %dx%d", footage.originalName, footage.duration, footage.width, footage.height))
        footage.words = try await Transcriber.transcribe(package.media.appendingPathComponent(footage.file))
        print(String(format: "transcribed %d words in %.1f s: %@", footage.words.count, Date().timeIntervalSince(t0),
                     String(footage.transcript.prefix(160))))
        let skill = skills.skill("talking-head")
        var project = Project(title: video.deletingPathExtension().lastPathComponent, kind: .talkingHead,
                              skill: "talking-head", aspect: aspect ?? .portrait9x16, footage: footage)
        let t1 = Date()
        let suggestion = try await TalkingHead.suggestBeats(for: project, skill: skill, model: settings.model(for: .planning),
                                                            speaker: option("--speaker"))
        project.beats = suggestion.beats
        print(String(format: "graphics (%@, %.1f s)%@:", suggestion.usedModel ? "model" : "rules", Date().timeIntervalSince(t1),
                     suggestion.note.map { " — \($0)" } ?? ""))
        for b in project.beats { print(String(format: "  %5.1f–%5.1f  %@  %@", b.start, b.end, b.kind.label, b.headline)) }
        try package.save(project)

    case "suggest":
        // Plans graphics for an imported video with any model; prints them
        // without saving unless --save is given.
        var project = try package.load()
        if let f = project.footage, f.face == nil {
            project.footage?.face = await FaceLocator.locate(package.media.appendingPathComponent(f.file))
            print("face: \(project.footage?.face.map { "\($0)" } ?? "not found")")
            try package.save(project)
        }
        let requested = option("--model")?.split(separator: "@", maxSplits: 1).map(String.init)
        var chosen = requested.flatMap { settings.model($0[0]) } ?? settings.model(for: .planning)
        if let requested, requested.count == 2 { chosen?.model = requested[1] }
        let t0 = Date()
        let suggestion = try await TalkingHead.suggestBeats(for: project, skill: skills.skill("talking-head"), model: chosen,
                                                            speaker: option("--speaker"))
        print(String(format: "%@ (%@): %d graphics in %.1f s%@", chosen?.name ?? "rules", chosen?.model ?? "-",
                     suggestion.beats.count, Date().timeIntervalSince(t0), suggestion.note.map { " — \($0)" } ?? ""))
        for b in suggestion.beats { print(String(format: "  %5.1f–%5.1f  %-11@ %@", b.start, b.end, b.kind.label, b.headline)) }
        if args.contains("--save") { project.beats = suggestion.beats; try package.save(project) }

    case "cuts":
        // cuts <project> <calm|punchy|documentary|still> [--tighten]: set a talking-head video's cut style.
        var project = try package.load()
        guard let style = args.count > 2 ? CutStyle(rawValue: args[2]) : nil, let footage = project.footage else {
            print("cuts <project> <\(CutStyle.allCases.map(\.rawValue).joined(separator: "|"))> [--tighten]"); return
        }
        project.cutStyle = style
        project.tightenPauses = args.contains("--tighten")
        project.beats = TalkingHead.cuts(style, footage: footage, keeping: project.beats)
        try package.save(project)
        for b in project.beats where b.kind == .zoom { print(String(format: "  zoom %5.1f–%5.1f ×%.2f %@", b.start, b.end, b.params["scale"]?.number ?? 0, b.params["ease"]?.string ?? "snap")) }
        if project.tightenPauses {
            let kept = TalkingHead.keptRanges(footage.words, duration: footage.duration)
            print(String(format: "keeps %.1f of %.1f s", kept.reduce(0) { $0 + $1.upperBound - $1.lowerBound }, footage.duration))
        }

    case "th-params":
        // The overlay template's parameters, for debugging it in a browser.
        let data = try JSONSerialization.data(withJSONObject: TalkingHead.overlayParams(try package.load()).mapValues(\.foundation))
        print(String(decoding: data, as: UTF8.self))

    case "th-still":
        let project = try package.load()
        guard let footage = project.footage, args.count >= 3, let t = Double(args[2]) else { print("th-still <project> <seconds>"); return }
        let renderer = TemplateRenderer(format: project.format)
        _ = try await renderer.load(template: catalog.entry("th-overlay"), root: catalog.root,
                                    params: TalkingHead.overlayParams(project).mapValues(\.foundation), transparent: true)
        let overlay = try await renderer.frame(at: t)
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: package.media.appendingPathComponent(footage.file)))
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .zero; gen.requestedTimeToleranceAfter = .zero
        let (frame, _) = try await gen.image(at: CMTime(seconds: t, preferredTimescale: 600))
        let W = project.format.width, H = project.format.height
        let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let s = max(Double(W) / Double(frame.width), Double(H) / Double(frame.height))
        let fw = Double(frame.width) * s, fh = Double(frame.height) * s
        ctx.draw(frame, in: CGRect(x: (Double(W) - fw) / 2, y: (Double(H) - fh) / 2, width: fw, height: fh))
        ctx.draw(overlay, in: CGRect(x: 0, y: 0, width: W, height: H))
        let url = Spike.out.appendingPathComponent("th-\(args[2]).png")
        Spike.writePNG(ctx.makeImage()!, to: url)
        print(url.path)

    case "sample":
        var project = Project.sample(title: package.url.deletingPathExtension().lastPathComponent)
        if let v = option("--voice") { project.voice = parseVoice(v) }
        _ = try ProjectPackage.create(at: package.url, project: project)
        print("created \(package.url.path) with \(project.scenes.count) scenes, voice \(project.voice.label)")

    case "voicetrack":
        // clipforge voicetrack <project.clipforge> <script.txt> [--voice engine:voice]
        guard args.count >= 3 else { print("usage: voicetrack <project> <script.txt> [--voice engine:voice]"); exit(2) }
        if !FileManager.default.fileExists(atPath: package.url.path) {
            _ = try ProjectPackage.create(at: package.url, project: Project.sample(title: "Voice track test"))
        }
        let script = try String(contentsOf: URL(fileURLWithPath: args[2]), encoding: .utf8)
        let loaded = try package.load()
        let voice = option("--voice").map(parseVoice) ?? loaded.voice
        let t0 = Date()
        let track = try await VoiceTrackBuilder(settings: settings).build(script: script, voice: voice, into: package) {
            print("  \($0)")
        }
        let data = try JSONEncoder().encode(track)
        try data.write(to: package.url.appendingPathComponent("voicetrack.json"))
        print(String(format: "track %.1f s, %d words, %.0f%% heard, built in %.1f s", track.duration, track.words.count,
                     track.heardFraction * 100, Date().timeIntervalSince(t0)))
        for (p, start) in track.paragraphStarts.enumerated() {
            if let first = track.words.first(where: { $0.paragraph == p }) {
                print(String(format: "  paragraph %d starts %.2f s, first word \"%@\" at %.2f s (%@)", p + 1, start,
                             first.text, first.start, first.heard ? "heard" : "estimated"))
            }
        }
        for f in track.fallbacks { print("  fallback: \(f)") }

    case "narrate":
        var project = try package.load()
        if let v = option("--voice") { project.voice = parseVoice(v) }
        let force = args.contains("--force")
        for i in project.scenes.indices where force || !project.scenes[i].narrationIsCurrent(voice: project.voice) {
            let t0 = Date()
            let n = try await Narrator(settings: settings).narrate(project.scenes[i].script, voice: project.voice, into: package)
            project.scenes[i].narration = n
            print(String(format: "scene %d: %.1f s in %.1f s by %@%@", i + 1, n.duration, Date().timeIntervalSince(t0),
                         (n.spokenBy ?? n.voice).label(in: settings),
                         n.fallbackReason.map { " (fallback: \($0))" } ?? ""))
        }
        try package.save(project)
        package.pruneMedia(keeping: project)

    case "stills":
        var project = try package.load()
        if let aspect { project.aspect = aspect }
        let renderer = TemplateRenderer(format: project.format)
        for (i, scene) in project.scenes.enumerated() {
            let params = project.effectiveParams(for: scene, manifest: catalog.manifest(scene.template))
            let d = try await renderer.load(template: catalog.entry(scene.template), root: catalog.root,
                                            params: params.mapValues(\.foundation), transparent: false)
            let url = Spike.out.appendingPathComponent("still-\(project.aspect.shortLabel.replacingOccurrences(of: ":", with: "x"))-\(i + 1).png")
            Spike.writePNG(try await renderer.frame(at: d - 0.3), to: url)
            print(url.path)
        }

    case "review":
        var project = try package.load()
        if let aspect { project.aspect = aspect }
        // --model id, or id@model-name to try another model on the same provider.
        let requested = option("--model")?.split(separator: "@", maxSplits: 1).map(String.init)
        var chosen = requested.flatMap { settings.model($0[0]) } ?? settings.model(for: .vision)
        if let requested, requested.count == 2 { chosen?.model = requested[1] }
        guard let profile = chosen else {
            print("no vision model configured"); return
        }
        print("reviewing with \(profile.name) (\(profile.model))")
        let reviews = try await FrameReviewer(catalog: catalog, profile: profile).review(project)
        for (i, r) in reviews.enumerated() {
            print(String(format: "scene %d  %@  %.1f s  %@", i + 1, r.ok ? "OK   " : "ISSUE", r.seconds, r.summary))
            for issue in r.issues { print("    [\(issue.severity)] \(issue.problem) → \(issue.fix)") }
        }

    case "export":
        var project = try package.load()
        if let aspect { project.aspect = aspect }
        let t0 = Date()
        var last = ""
        let report: @MainActor (ExportPipeline.Progress) -> Void = { p in
            if p.message != last { last = p.message; print(String(format: "%3.0f%% %@", p.fraction * 100, p.message)) }
        }
        if project.kind == .faceless {
            guard let looksRoot = LookCatalog.locateRoot() else { throw CocoaError(.fileNoSuchFile) }
            let exporter = FacelessExporter(package: package, templates: catalog, looks: LookCatalog(root: looksRoot))
            let urls: [URL]
            if let aspect { urls = [try await exporter.export(project, aspect: aspect, progress: report)] }
            else { urls = try await exporter.exportAll(project, progress: report) }
            for url in urls { print("exported \(url.path)") }
            print(String(format: "done in %.1f s, peak app memory %.0f MB", Date().timeIntervalSince(t0),
                         MemoryProbe.footprintMB()))
            break
        }
        let url = project.kind == .talkingHead
            ? try await TalkingHeadExporter(package: package, catalog: catalog).export(project, progress: report)
            : try await ExportPipeline(package: package, catalog: catalog).export(project, progress: report)
        print(String(format: "exported %@ in %.1f s, peak app memory %.0f MB", url.path,
                     Date().timeIntervalSince(t0), MemoryProbe.footprintMB()))

    case "thumbnails", "carousel":
        // thumbnails|carousel <project>: stills from the finished video.
        let project = try package.load()
        let maker = StillMaker(package: package, settings: settings,
                               looks: LookCatalog.locateRoot().map { LookCatalog(root: $0) }, templates: catalog)
        let urls = command == "thumbnails" ? try await maker.thumbnails(project)
                                            : try await maker.carousel(project, live: args.contains("--live"))
        for u in urls { print(u.path) }

    case "write":
        // write <project> "<idea>" [--minutes 9]: writes a script into <project>/script.txt (AI calls counted for it).
        let minutes = option("--minutes").flatMap(Double.init) ?? 1
        try FileManager.default.createDirectory(at: package.url, withIntermediateDirectories: true)
        let t0 = Date()
        let r = try await ScriptWriter.write(.init(idea: args[2], minutes: minutes, wordsPerMinute: 152),
                                             writers: ScriptWriter.writers(preferred: [], settings: settings)) { print("  \($0)") }
        try ("# " + r.title + "\n\n" + r.script).write(to: package.url.appendingPathComponent("script.txt"), atomically: true, encoding: .utf8)
        print(String(format: "%@: %d words in %.0f s", r.title, r.script.split(separator: " ").count, Date().timeIntervalSince(t0)))

    case "design":
        var project = try package.load()
        guard var plan = project.faceless, let looksRoot = LookCatalog.locateRoot(),
              let look = LookCatalog(root: looksRoot).look(plan.look) else { print("not a faceless project"); exit(2) }
        let only = option("--shots").map { Set($0.split(separator: ",").compactMap { Int($0).map { $0 - 1 } }) }
        var designer = ShotDesigner(look: look, templates: catalog, settings: settings)
        if let s = option("--batch-seconds").flatMap(Double.init) { designer.batchSeconds = s }
        let report = try await designer.design(&plan, title: project.title, only: only) { print("  \($0)") }
        print(report)
        project.faceless = plan
        try package.save(project)

    case "studio-look":
        // studio-look <project with a voice track, for sample params> <style id> <new look id> [--model m]
        guard args.count >= 4 else { print("usage: studio-look <sample project> <style id> <look id> [--model m]"); exit(2) }
        let project = try package.load()
        guard let plan = project.faceless, let looksRoot = LookCatalog.locateRoot() else { print("need a faceless project"); exit(2) }
        let looks = LookCatalog(root: looksRoot)
        guard let style = Studio.styles().first(where: { $0.id == args[2] }) else { print("unknown style \(args[2]); see studio-styles"); exit(2) }
        let look = looks.look(plan.look)!
        let exporter = FacelessExporter(package: package, templates: catalog, looks: looks)
        let sample = Studio.neutralSample(exporter.filmParams(plan: plan, project: project, look: look, aspect: .landscape16x9,
                                                              format: AspectPreset.landscape16x9.format(fps: 30)))
        let t0 = Date()
        let r = try await Studio.makeLook(style: style, id: args[3], builtInLooks: looksRoot, sample: sample, model: option("--model")) {
            print("  \($0)")
        }
        print(String(format: "look %@ in %.0f s at %@", r.lookID, Date().timeIntervalSince(t0), r.folder.path))
        for p in r.problems { print("  problem: \(p)") }
        for s in r.stills { print("  still: \(s.path)") }
        if !r.problems.isEmpty { exit(1) }

    case "shorts":
        // shorts <long project> [--count 3] [--no-design] [--export]
        let project = try package.load()
        guard let plan = project.faceless, let looksRoot = LookCatalog.locateRoot(),
              let look = LookCatalog(root: looksRoot).look(plan.look) else { print("not a faceless project"); exit(2) }
        let maker = ShortsMaker()
        let moments = maker.moments(in: plan, count: Int(option("--count") ?? "3") ?? 3)
        for (i, m) in moments.enumerated() {
            print(String(format: "moment %d: paragraphs %d–%d, %.1f–%.1f s (%.0f s), score %.1f", i + 1, m.first, m.last,
                         m.start, m.end, m.duration, m.score))
            let dir = package.url.deletingLastPathComponent()
            let base = package.url.deletingPathExtension().lastPathComponent
            var url = dir.appendingPathComponent("\(base) Short \(i + 1).clipforge")
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            url = dir.appendingPathComponent("\(base) Short \(i + 1).clipforge")
            var (pkg, short) = try maker.makeShort(from: project, package: package, moment: m, look: look, into: url)
            if !args.contains("--no-design"), var p = short.faceless {
                do {
                    let r = try await ShotDesigner(look: look, templates: catalog, settings: settings).design(&p, title: short.title) { print("  \($0)") }
                    print("  \(r)")
                    short.faceless = p
                    try pkg.save(short)
                } catch { print("  design skipped: \(error)") }
            }
            print("  \(short.title) · \(short.faceless!.shots.count) shots → \(pkg.url.path)")
            if args.contains("--export") {
                let url = try await FacelessExporter(package: pkg, templates: catalog, looks: LookCatalog(root: looksRoot))
                    .export(short, aspect: .portrait9x16)
                print("  exported \(url.path)")
            }
            _ = pkg
        }

    case "faceless":
        guard args.count >= 3 else {
            print("usage: faceless <project> <script.txt> [--look id] [--formats 16:9,9:16] [--voice engine:voice]"); exit(2)
        }
        let lookID = option("--look") ?? LookCatalog.defaultLookID
        guard let looksRoot = LookCatalog.locateRoot() else { throw CocoaError(.fileNoSuchFile) }
        let looks = LookCatalog(root: looksRoot)
        guard let look = looks.look(lookID) else { print("unknown look \(lookID)"); exit(2) }
        let script = try String(contentsOf: URL(fileURLWithPath: args[2]), encoding: .utf8)
        let formats = option("--formats").map { list in
            list.split(separator: ",").compactMap { a in AspectPreset.allCases.first { $0.shortLabel == a } }
        } ?? look.defaultFormats
        var project = (try? package.load()) ?? Project(title: URL(fileURLWithPath: args[1]).deletingPathExtension().lastPathComponent,
                                                         kind: .faceless)
        project.kind = .faceless
        project.formats = formats
        project.aspect = formats.first ?? .landscape16x9
        if let v = option("--voice") { project.voice = parseVoice(v) }
        if let c = option("--captions").flatMap(CaptionSettings.Style.init(rawValue:)) { project.captions.style = c }
        else if let c = look.captions { project.captions = c }
        if let m = option("--motion").flatMap(MotionStyle.init(rawValue:)) { project.motion = m }
        var plan = project.faceless ?? FacelessPlan(look: look.id, chapters: [])
        plan.look = look.id
        plan.chapters = FacelessPlan.chapters(from: script)
        if let music = option("--music") { plan.sound.music = music == "none" ? nil : music }
        else if let mood = look.music { plan.sound.music = "bed:" + mood }
        if !FileManager.default.fileExists(atPath: package.url.path) {
            _ = try ProjectPackage.create(at: package.url, project: project)
        }
        let t0 = Date()
        if !plan.voiceIsCurrent || plan.voiceTrack?.voice != project.voice {
            plan.voiceTrack = try await VoiceTrackBuilder(settings: settings).build(script: plan.script, voice: project.voice,
                                                                                    into: package) { print("  \($0)") }
        }
        let track = plan.voiceTrack!
        let range = look.shotRange(for: project.aspect)
        plan.shots = ShotPlanner.plan(track, minSeconds: range.min, maxSeconds: range.max)
        ShotFiller.fill(&plan, look: look)
        if !args.contains("--no-design") {
            do {
                let report = try await ShotDesigner(look: look, templates: catalog, settings: settings)
                    .design(&plan, title: project.title) { print("  \($0)") }
                print("  \(report)")
            } catch { print("  shot design skipped: \(error)") }
        }
        project.faceless = plan
        try package.save(project)
        package.pruneMedia(keeping: project)
        print(String(format: "%@ · %d chapters · %.1f s voice (%.0f%% words heard) · %d shots · %@ · built in %.1f s",
                     look.name, plan.chapters.count, track.duration, track.heardFraction * 100, plan.shots.count,
                     formats.map(\.shortLabel).joined(separator: " + "), Date().timeIntervalSince(t0)))
        for (i, t) in plan.timings().enumerated().prefix(12) {
            print(String(format: "  %5.2f–%5.2f  %@  %@", t.start, t.end, plan.shots[i].template ?? "film",
                         plan.words(of: i).map(\.text).joined(separator: " ")))
        }
        for f in track.fallbacks { print("  fallback: \(f)") }

    default:
        print("unknown command \(command)")
    }
} }
