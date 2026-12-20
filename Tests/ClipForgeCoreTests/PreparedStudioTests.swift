import Foundation
import Testing
@testable import ClipForgeCore

private func style(_ recipe: PreparedStudioLook, at root: URL) -> Studio.Style {
    .init(id: recipe.rawValue, name: recipe.name, category: "Explainer", summary: recipe.summary,
          source: "lemo-opuscar", guide: root.appendingPathComponent("missing.md"), folder: root, poster: nil)
}

private var noModels: AppSettings {
    .init(speechEngines: [], speechFallbacks: [], models: [], taskModels: [:])
}

@Test func preparedRecipesNeedNoExternalBuilder() async throws {
    let root = try #require(LookCatalog.locateRoot())
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: tmp) }
    for recipe in PreparedStudioLook.allCases {
        let s = style(recipe, at: tmp)
        #expect(s.isPrepared)
        #expect(Studio.canPrepare(s))
        let folder = tmp.appendingPathComponent(recipe.name)
        try recipe.write(style: s, id: recipe.name, builtInLooks: root, folder: folder)
        let look = try JSONDecoder().decode(Look.self, from: Data(contentsOf: folder.appendingPathComponent("look.json")))
        #expect(look.kind == .film)
        #expect(look.preparedRenderer == "board-v1")
        #expect(look.defaultFormats == [.landscape16x9, .portrait9x16])
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("board.js").path))
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("recipe.js").path))
        var plan = FacelessPlan(look: look.id, chapters: [], shots: [.init(firstWord: 0)])
        let report = try await ShotDesigner(look: look, templates: nil, settings: noModels).design(&plan, title: "Test")
        #expect(report.kept == 1)
        #expect(report.designed == 0)
    }
}

@Test @MainActor func missingSamplesCannotPublishPreparedLook() async throws {
    let root = try #require(LookCatalog.locateRoot())
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: tmp) }
    let r = try await Studio.makeLook(style: style(.white, at: tmp), id: "test", builtInLooks: root, sample: [:],
                                      settings: noModels, destinationRoot: tmp)
    #expect(r.problems.count == 2)
    #expect(!FileManager.default.fileExists(atPath: r.folder.path))
    #expect((try FileManager.default.contentsOfDirectory(atPath: tmp.path)).isEmpty)
}

@Test func oldLooksStillDecode() throws {
    let root = try #require(LookCatalog.locateRoot())
    let catalog = LookCatalog(root: root, includeUser: false)
    let old = try #require(catalog.look("cutout-tale"))
    #expect(old.preparedRenderer == nil)
}

@Test func keylessLocalModelHasEndpointWithoutAKey() throws {
    let model = ModelProfile(id: "offline", name: "Offline", baseURL: "http://127.0.0.1:11434/v1",
                             model: "small-model", vision: false, needsKey: false)
    #expect(model.isReady)
    #expect(model.endpoint?.apiKey == nil)
}

// Opt in on a Mac with a WindowServer/WebKit session. No model or voice calls.
@Test(.enabled(if: ProcessInfo.processInfo.environment["CLIPFORGE_RENDER_TEST"] == "1"))
@MainActor func preparedBoardsRenderBothShapes() async throws {
    let root = try #require(LookCatalog.locateRoot())
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("clipforge-board-preview-\(UUID().uuidString)")
    let shots: [JSONValue] = [
        .object(["start": .number(0), "end": .number(3), "text": .string("Why do cats knock objects off tables?")]),
        .object(["start": .number(3), "end": .number(6), "text": .string("A cat can sleep for 16 hours a day.")]),
        .object(["start": .number(6), "end": .number(9), "text": .string("First watch, then reach, then tap."),
                 "layout": .string("process"), "headline": .string("How cats explore"),
                 "items": .array([.string("Watch"), .string("Reach"), .string("Tap")])]),
        .object(["start": .number(9), "end": .number(12), "text": .string("Compare curiosity and play."),
                 "layout": .string("compare"), "items": .array([.string("Curiosity"), .string("Play")])])
    ]
    for recipe in PreparedStudioLook.allCases {
        let start = Date()
        let r = try await Studio.makeLook(style: style(recipe, at: tmp), id: recipe.name,
                                          builtInLooks: root, sample: ["duration": .number(12), "shots": .array(shots)],
                                          settings: noModels, destinationRoot: tmp)
        #expect(r.problems.isEmpty, "\(r.problems)")
        #expect(r.stills.count == 8)
        if r.problems.isEmpty { print("Board preview: \(r.folder.path), \(Date().timeIntervalSince(start))s") }
    }
}

@Test func weakModelShotNumbersAreValidated() throws {
    let reply = #"{"shots":[{"n":1,"headline":"Valid"},{"n":1e30,"headline":"Too large"},{"n":-1,"headline":"Negative"},{"n":2.5,"headline":"Fractional"}]}"#
    let result = try #require(ShotDesigner.parse(reply))
    #expect(result.count == 1)
    #expect(result[1]?["headline"]?.string == "Valid")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["BOARD_SAMPLE"] != nil))
@MainActor func benchmarkBoards() async throws {
    let env = ProcessInfo.processInfo.environment
    let package = ProjectPackage(url: URL(fileURLWithPath: try #require(env["BOARD_SAMPLE"])))
    let dest = package.url.deletingLastPathComponent()
    let looks = LookCatalog(root: dest, includeUser: false)
    let templates = try TemplateCatalog(root: #require(TemplateCatalog.locateRoot()))
    for recipe in PreparedStudioLook.allCases {
        var project = try package.load()
        var plan = try #require(project.faceless)
        plan.look = recipe.name
        for i in plan.shots.indices {
            plan.shots[i].template = nil
            plan.shots[i].params = [:]
            plan.shots[i].overrides = [:]
        }
        let look = try #require(looks.look(recipe.name))
        var settings = noModels
        if let model = env["BOARD_LOCAL"] {
            settings.models = [.init(id: "local", name: "Local", baseURL: "http://127.0.0.1:18343/v1", model: model, vision: false, needsKey: false)]
            settings.taskModels["planning"] = "local"
        }
        let start = Date()
        let report = try await ShotDesigner(look: look, templates: templates, settings: settings).design(&plan, title: project.title)
        print("BENCH", recipe.name, report.designed, report.kept, Date().timeIntervalSince(start))
        project.faceless = plan
        for aspect in [AspectPreset.landscape16x9, .portrait9x16] {
            let t = Date()
            let url = dest.appendingPathComponent("\(recipe.name)-\(aspect.shortLabel).mp4")
            _ = try await FacelessExporter(package: package, templates: templates, looks: looks).export(project, aspect: aspect, to: url)
            print("BENCH", url.lastPathComponent, Date().timeIntervalSince(t))
        }
    }
}

@Test func boardTextStaysWithItsNarration() {
    var fields: [String: JSONValue] = ["headline": .string("Video: reg-45s"), "value": .number(2),
                                       "items": .array([.string("cats"), .string("chapter: Main")])]
    ShotDesigner.groundBoard(&fields, narration: "Cats sleep 12 hours.")
    #expect(fields.isEmpty)
    fields["headline"] = .string("Cats sleep")
    ShotDesigner.groundBoard(&fields, narration: "Cats sleep 12 hours.")
    #expect(fields["headline"]?.string == "Cats sleep")
}

@Test func narrationRejectsLeakedWritingPrompts() {
    #expect(ScriptWriter.echoesInstructions("Write a narration of 114 words (no more than 119) about: Cats"))
    #expect(ScriptWriter.echoesInstructions("You write narration for faceless YouTube videos."))
    #expect(!ScriptWriter.echoesInstructions("Cats are predators wired to test their environment."))
}

@Test func stillPlansWorkWithoutAModel() {
    let shots = [(i: 1, t: 1.0, text: "Cats explore by tapping objects."),
                 (i: 2, t: 3.0, text: "They learn how objects move.")]
    let thumbs = StillMaker.localThumbnails(title: "Why cats tap", shots: shots, count: 3)
    let slides = StillMaker.localSlides(title: "Why cats tap", shots: shots)
    #expect(thumbs.count == 3)
    #expect(slides.count == 2)
    #expect(thumbs.allSatisfy { $0["moment"] as? Int != nil && !($0["text"] as? String ?? "").isEmpty })
    #expect(slides.allSatisfy { !($0["head"] as? String ?? "").isEmpty })
    #expect(StillMaker.localSlides(title: "Empty", shots: []).isEmpty)
}
