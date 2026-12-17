// clipforge: headless access to the same core the app uses.
//
//   clipforge sample  <project.clipforge> [--voice kik-voice]
//   clipforge narrate <project.clipforge>
//   clipforge stills  <project.clipforge> [--aspect 9:16]   (one PNG per scene, mid-scene)
//   clipforge export  <project.clipforge> [--aspect 9:16]
import ClipForgeCore
import Foundation

let args = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
guard args.count >= 2 else {
    print("usage: clipforge sample|narrate|stills|export <project.clipforge> [--aspect 16:9|9:16|1:1|4:5] [--voice title]")
    exit(2)
}
let command = args[0]
let package = ProjectPackage(url: URL(fileURLWithPath: args[1]))
let aspect = option("--aspect").flatMap { a in AspectPreset.allCases.first { $0.shortLabel == a } }

Spike.run {
    guard let root = TemplateCatalog.locateRoot() else { throw CocoaError(.fileNoSuchFile) }
    let catalog = try TemplateCatalog(root: root)
    switch command {
    case "sample":
        var project = Project.sample(title: package.url.deletingPathExtension().lastPathComponent)
        if let v = option("--voice") { project.voice = VoiceChoice(provider: .fishAudio, name: v) }
        _ = try ProjectPackage.create(at: package.url, project: project)
        print("created \(package.url.path) with \(project.scenes.count) scenes, voice \(project.voice.label)")

    case "narrate":
        var project = try package.load()
        for i in project.scenes.indices where !project.scenes[i].narrationIsCurrent(voice: project.voice) {
            let t0 = Date()
            project.scenes[i].narration = try await Narrator(voice: project.voice).narrate(project.scenes[i].script, into: package)
            print(String(format: "scene %d: %.1f s of narration in %.1f s", i + 1,
                         project.scenes[i].narration!.duration, Date().timeIntervalSince(t0)))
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

    case "export":
        var project = try package.load()
        if let aspect { project.aspect = aspect }
        let t0 = Date()
        var last = ""
        let url = try await ExportPipeline(package: package, catalog: catalog).export(project) { p in
            if p.message != last { last = p.message; print(String(format: "%3.0f%% %@", p.fraction * 100, p.message)) }
        }
        print(String(format: "exported %@ in %.1f s, peak app memory %.0f MB", url.path,
                     Date().timeIntervalSince(t0), MemoryProbe.footprintMB()))

    default:
        print("unknown command \(command)")
    }
}
