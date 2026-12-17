import AVFoundation
import ClipForgeCore
import SwiftUI

/// Workspace for faceless videos: the outline (chapters and shots) on the
/// left; the stage bar, the player and the timeline in the middle; details on
/// the right. Everything slow runs in the background (see Activity).
struct FacelessWorkspace: View {
    @Bindable var model: AppModel

    var body: some View {
        NavigationSplitView {
            FacelessOutline(model: model)
                .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 380)
        } detail: {
            VStack(spacing: 0) {
                StageBar(model: model)
                Divider()
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        switch model.stage {
                        case .script: ScriptStage(model: model)
                        default:
                            FilmPlayerArea(model: model)
                            Divider()
                            ShotTimeline(model: model).frame(height: 78)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    Divider()
                    Group {
                        switch model.stage {
                        case .script: ScriptHelp(model: model)
                        case .voice: SoundPanel(model: model)
                        case .pictures: ShotInspector(model: model)
                        case .review: ReviewPanel(model: model)
                        case .deliver: DeliverPanel(model: model)
                        }
                    }
                    .frame(width: 340)
                }
            }
        }
    }
}

// MARK: - Stage bar

struct StageBar: View {
    @Bindable var model: AppModel

    enum Status { case done, stale, todo, warn }

    func status(_ s: FacelessStage) -> Status {
        guard let plan = model.project.faceless else { return .todo }
        switch s {
        case .script: return plan.chapters.isEmpty ? .todo : .done
        case .voice: return plan.voiceTrack == nil ? .todo : plan.voiceIsCurrent ? .done : .stale
        case .pictures: return plan.shots.isEmpty ? .todo : plan.voiceIsCurrent ? .done : .stale
        case .review: return model.facelessChecks.contains { $0.level != .ok } ? .warn : .done
        case .deliver:
            let exports = model.facelessExports
            return exports.isEmpty ? .todo : exports.count < model.project.exportFormats.count ? .warn : .done
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(FacelessStage.allCases.enumerated()), id: \.element) { i, s in
                if i > 0 { Image(systemName: "chevron.compact.right").foregroundStyle(.tertiary) }
                Button { model.stage = s } label: {
                    HStack(spacing: 7) {
                        dot(status(s))
                        Text(s.label).fontWeight(model.stage == s ? .semibold : .regular)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(model.stage == s ? Color.accentColor.opacity(0.14) : .clear, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
                .help(help(s))
            }
            Spacer()
            if let look = model.currentLook {
                Text(look.name).font(.callout).foregroundStyle(.secondary)
            }
            if let plan = model.project.faceless, plan.voiceTrack != nil {
                Text(clock(plan.duration)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
    }

    @ViewBuilder func dot(_ s: Status) -> some View {
        switch s {
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .stale: Image(systemName: "arrow.triangle.2.circlepath.circle.fill").foregroundStyle(.orange)
        case .warn: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.yellow)
        case .todo: Image(systemName: "circle").foregroundStyle(.tertiary)
        }
    }

    func help(_ s: FacelessStage) -> String {
        switch status(s) {
        case .stale: "\(s.label) is out of date: the script changed"
        case .warn: "\(s.label) has something to look at"
        case .done: "\(s.label) is done"
        case .todo: "\(s.label) is next"
        }
    }
}


/// m:ss, for lengths and chapter times.
func clock(_ t: Double) -> String {
    let s = max(0, Int(t.rounded(.down)))
    return String(format: "%d:%02d", s / 60, s % 60)
}

// MARK: - Outline

struct FacelessOutline: View {
    @Bindable var model: AppModel

    var body: some View {
        let plan = model.project.faceless
        let timings = plan?.timings() ?? []
        List(selection: Binding(get: { model.selectedShot }, set: { id in
            guard let id else { return }
            model.select(shot: id, seek: !(model.playback?.isPlaying ?? false))
            if model.stage == .script { model.stage = .pictures }
        })) {
            if let plan {
                ForEach(Array(plan.shotsByChapter.enumerated()), id: \.offset) { ci, range in
                    Section {
                        // Keyed by shot id: index keys left stale rows after opening another project.
                        ForEach(range.map { (i: $0, id: plan.shots[$0].id) }, id: \.id) { item in
                            let i = item.i
                            ShotRow(index: i, time: i < timings.count ? timings[i].start : 0,
                                    text: plan.words(of: i).map(\.text).joined(separator: " "),
                                    shot: plan.shots[i])
                                .tag(plan.shots[i].id)
                        }
                    } header: {
                        HStack {
                            Text(ci < plan.chapters.count ? plan.chapters[ci].title : "Chapter \(ci + 1)")
                            Spacer()
                            if let first = range.first, first < timings.count {
                                Text(clock(timings[first].start)).monospacedDigit()
                            }
                        }
                    }
                }
            }
        }
        .overlay {
            if plan?.shots.isEmpty ?? true {
                ContentUnavailableView("No shots yet", systemImage: "film.stack",
                                       description: Text("Write or paste the script, then build the voice and shots."))
            }
        }
    }
}

struct ShotRow: View {
    let index: Int
    let time: Double
    let text: String
    let shot: Shot

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(index + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 26, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                Text(text).lineLimit(2)
                HStack(spacing: 6) {
                    Text(clock(time)).monospacedDigit()
                    if let t = shot.template { Text(t) }
                    if let f = shot.params["framing"]?.string { Text(f) }
                    if let n = shot.params["overlays"]?.array?.count, n > 0 { Label("\(n)", systemImage: "sparkles") }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Player

struct FilmPlayerArea: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                if let playback = model.playback, let plan = model.project.faceless, let look = model.currentLook,
                   let looks = model.looks, let catalog = model.catalog, let package = model.package {
                    let aspect = model.previewAspect
                    let format = aspect.format(fps: model.project.fps)
                    FilmPlayer(model: model, playback: playback, plan: plan, look: look, looks: looks, catalog: catalog,
                               package: package, aspect: aspect, format: format)
                        .aspectRatio(CGFloat(format.width) / CGFloat(format.height), contentMode: .fit)
                        .overlay { if model.showSafeArea { SafeAreaGuide(aspect: aspect) } }
                        .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
                        .padding(20)
                } else {
                    ContentUnavailableView("Nothing to play yet", systemImage: "play.rectangle",
                                           description: Text("Build the voice from the script first."))
                }
            }
            Divider()
            HStack(spacing: 10) {
                if let playback = model.playback { Transport(playback: playback, model: model) }
                Picker("Shape", selection: $model.previewAspect) {
                    ForEach([AspectPreset.landscape16x9, .portrait9x16], id: \.self) { Text($0.shortLabel).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 110).padding(.trailing, 12)
                .help("Preview shape")
            }
        }
    }
}

/// The look's page drawn at the playhead, with the captions on top, while the
/// voice plays. Same renderer as the export, so what you see is what you get.
struct FilmPlayer: NSViewRepresentable {
    let model: AppModel
    let playback: Playback
    let plan: FacelessPlan
    let look: Look
    let looks: LookCatalog
    let catalog: TemplateCatalog
    let package: ProjectPackage
    let aspect: AspectPreset
    let format: RenderFormat

    func makeNSView(context: Context) -> FilmPlayerView { FilmPlayerView() }

    func updateNSView(_ view: FilmPlayerView, context: Context) {
        var h = Hasher()
        h.combine(plan); h.combine(aspect); h.combine(model.project.captions.style); h.combine(model.project.motion)
        let key = h.finalize()
        let model = self.model
        playback.onTick = { [weak view] t in
            view?.seek(t)
            if model.playback?.isPlaying == true { model.syncSelection(to: t) }
        }
        guard key != view.loadedKey, let page = look.page else { return }
        view.loadedKey = key
        let exporter = FacelessExporter(package: package, templates: catalog, looks: looks)
        let params = exporter.filmParams(plan: plan, project: model.project, look: look, aspect: aspect, format: format)
        view.loadFilm(page: looks.folder(look.id).appendingPathComponent(page), root: looks.root.deletingLastPathComponent(),
                      params: params, format: format, at: playback.currentTime)
        if let track = plan.voiceTrack, model.project.captions.style != .off {
            view.captions.isHidden = false
            view.captions.show(entry: catalog.entry("captions"), root: catalog.root,
                               params: FacelessExporter.captionParams(track: track, style: model.project.captions.style,
                                                                      aspect: aspect, duration: plan.duration),
                               format: format, transparent: true, at: playback.currentTime)
        } else { view.captions.isHidden = true }
    }
}

final class FilmPlayerView: NSView {
    var loadedKey = 0
    let captions = RenderedFrameView()
    private var renderer: TemplateRenderer?
    private var ready = false
    private var wanted: Double?
    private var rendering = false
    private var duration = 0.0
    private var loadTask: Task<Void, Never>?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.contentsGravity = .resizeAspect
        addSubview(captions)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() { super.layout(); captions.frame = bounds }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func loadFilm(page: URL, root: URL, params: [String: JSONValue], format: RenderFormat, at t: Double) {
        ready = false
        loadTask?.cancel()
        let foundation = (JSONValue.object(params).foundation as? [String: Any]) ?? [:]
        let key = loadedKey
        loadTask = Task { [weak self] in
            guard let self else { return }
            if renderer == nil || renderer?.format != format { renderer = TemplateRenderer(format: format) }
            guard let renderer else { return }
            do {
                let d = try await renderer.load(page: page, servedFrom: root, params: foundation)
                guard !Task.isCancelled, key == loadedKey else { return }
                duration = d; ready = true
                // The film fades in from black; show a real frame when parked at the start.
                let at = wanted ?? t
                seek(at < 0.5 ? 0.6 : at)
            } catch { FileHandle.standardError.write(Data("film preview: \(error)\n".utf8)) }
        }
    }

    func seek(_ t: Double) {
        wanted = t
        captions.seek(t)
        guard ready, !rendering, let renderer else { return }
        rendering = true
        Task { [weak self] in
            guard let self else { return }
            while let t = wanted {
                wanted = nil
                if let image = try? await renderer.frame(at: min(max(0, t), max(0, duration - 0.01))) {
                    CATransaction.begin(); CATransaction.setDisableActions(true)
                    layer?.contents = image
                    CATransaction.commit()
                }
            }
            rendering = false
        }
    }
}

// MARK: - Timeline

struct ShotTimeline: View {
    @Bindable var model: AppModel
    private let perSecond: CGFloat = 16

    var body: some View {
        let plan = model.project.faceless
        let timings = plan?.timings() ?? []
        let chapterStarts = Set((plan?.shotsByChapter ?? []).compactMap(\.first))
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                ZStack(alignment: .topLeading) {
                    HStack(spacing: 2) {
                        ForEach(Array(zip(timings.indices, timings)).filter { $0.0 < plan!.shots.count }, id: \.0) { i, t in
                            let shot = plan!.shots[i]
                            let selected = shot.id == model.selectedShot
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(i + 1)").font(.caption2.monospacedDigit().bold())
                                Text(plan!.words(of: i).map(\.text).joined(separator: " "))
                                    .font(.caption2).lineLimit(2).foregroundStyle(.secondary)
                            }
                            .padding(5)
                            .frame(width: max(18, CGFloat(t.end - t.start) * perSecond - 2), height: 52, alignment: .topLeading)
                            .background(RoundedRectangle(cornerRadius: 5)
                                .fill(selected ? Color.accentColor.opacity(0.35)
                                      : (shot.params["overlays"]?.array?.isEmpty == false || shot.template != nil)
                                        ? Color.secondary.opacity(0.16) : Color.secondary.opacity(0.07)))
                            .overlay(alignment: .leading) {
                                if chapterStarts.contains(i) { Rectangle().fill(Color.accentColor).frame(width: 2) }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                            .onTapGesture { model.select(shot: shot.id) }
                            .id(shot.id)
                        }
                    }
                    if let playback = model.playback {
                        Playhead(playback: playback, perSecond: perSecond)
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 12)
            }
            .onChange(of: model.selectedShot) { _, id in
                if let id { withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) } }
            }
        }
    }
}

private struct Playhead: View {
    let playback: Playback
    let perSecond: CGFloat
    var body: some View {
        Rectangle().fill(Color.red).frame(width: 2, height: 56)
            .offset(x: CGFloat(playback.currentTime) * perSecond)
            .allowsHitTesting(false)
    }
}

// MARK: - Script

struct ScriptStage: View {
    @Bindable var model: AppModel
    @State private var text = ""
    @State private var loaded = false

    private var words: Int { text.split { $0.isWhitespace }.count }
    private var changed: Bool { text != model.facelessScript }

    var body: some View {
        VStack(spacing: 0) {
            TextEditor(text: $text)
                .font(.system(size: 15))
                .lineSpacing(4)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 28).padding(.vertical, 18)
                .frame(maxWidth: 820)
                .frame(maxWidth: .infinity)
            Divider()
            HStack(spacing: 14) {
                Text("\(words) words · about \(clock(Double(words) / ScriptWriter.wordsPerMinute * 60))")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Text("Start a chapter with ## Title").font(.callout).foregroundStyle(.tertiary)
                Spacer()
                if changed {
                    Button("Revert") { text = model.facelessScript }
                }
                Button(model.project.faceless?.voiceTrack == nil ? "Build Voice and Shots" : "Apply Changes") {
                    model.rebuildFaceless(script: text)
                    model.stage = .pictures
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(words == 0 || (!changed && model.project.faceless?.voiceIsCurrent == true))
                .help("Records the voice again where the words changed, then re-cuts and re-designs the shots")
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .onAppear { if !loaded { text = model.facelessScript; loaded = true } }
        .onChange(of: model.project.faceless?.chapters) { _, _ in if !changed || text.isEmpty { text = model.facelessScript } }
    }
}

struct ScriptHelp: View {
    @Bindable var model: AppModel
    var body: some View {
        Form {
            Section("What works") {
                Label("Open with the most surprising fact or a sharp question.", systemImage: "bolt")
                Label("Short sentences. One idea per paragraph.", systemImage: "text.alignleft")
                Label("Say exact numbers; they pop up on screen.", systemImage: "number")
                Label("Use ## to start a chapter. Chapters become YouTube chapters and Shorts candidates.", systemImage: "list.bullet.indent")
            }
            if let look = model.currentLook, !look.rules.isEmpty {
                Section("\(look.name) draws best when") {
                    ForEach(look.rules, id: \.self) { Text($0).font(.callout) }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Sound (voice stage)

struct SoundPanel: View {
    @Bindable var model: AppModel

    private var music: Binding<String> {
        Binding(
            get: {
                guard let m = model.project.faceless?.sound.music else { return "none" }
                return m.hasPrefix("bed:") ? String(m.dropFirst(4)) : "file"
            },
            set: { v in model.project.faceless?.sound.music = v == "none" ? nil : "bed:" + v }
        )
    }

    var body: some View {
        Form {
            Section("Voice") {
                VoiceMenu(model: model)
                if let track = model.project.faceless?.voiceTrack {
                    LabeledContent("Recorded", value: String(format: "%@ · %.0f%% of words timed", clock(track.duration), track.heardFraction * 100))
                }
                if model.project.faceless?.voiceIsCurrent == false || model.project.faceless?.voiceTrack?.voice != model.project.voice {
                    Button("Record Voice Again") { model.rebuildFaceless() }
                }
            }
            Section("Captions") {
                Picker("Style", selection: $model.project.captions.style) {
                    ForEach(CaptionSettings.Style.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            }
            Section("Music and sound") {
                Picker("Music", selection: music) {
                    Text("None").tag("none")
                    ForEach(MusicBed.Mood.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0.rawValue) }
                    if music.wrappedValue == "file" { Text("A music file").tag("file") }
                }
                if model.project.faceless?.sound.music != nil {
                    Slider(value: Binding(get: { model.project.faceless?.sound.musicLevel ?? -18 },
                                          set: { model.project.faceless?.sound.musicLevel = $0 }), in: -30 ... -8) {
                        Text("Music level")
                    } minimumValueLabel: { Text("Low") } maximumValueLabel: { Text("High") }
                }
                Toggle("Sound effects on cuts and pop-ins", isOn: Binding(get: { model.project.faceless?.sound.effects ?? true },
                                                                          set: { model.project.faceless?.sound.effects = $0 }))
                LabeledContent("Loudness", value: "−14 LUFS, peaks under −2 dB")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Shot inspector

struct ShotInspector: View {
    @Bindable var model: AppModel

    var body: some View {
        if let i = model.selectedShotIndex, let plan = model.project.faceless {
            let shot = plan.shots[i]
            let t = plan.timings()
            Form {
                Section {
                    Text(plan.words(of: i).map(\.text).joined(separator: " ")).font(.callout)
                } header: {
                    HStack {
                        Text("Shot \(i + 1)")
                        Spacer()
                        if i < t.count { Text(String(format: "%@ · %.1f s", clock(t[i].start), t[i].end - t[i].start)).monospacedDigit() }
                    }
                }
                if let fields = model.currentLook?.shotFields, shot.template == nil {
                    Section("Picture") {
                        ForEach(fields.keys.sorted().filter { $0 != "text" }, id: \.self) { key in
                            ShotFieldEditor(key: key, help: fields[key] ?? "", value: model.shotParamBinding(shot.id, key))
                        }
                    }
                } else {
                    Section("Template \(shot.template ?? "")") {
                        ForEach(shot.params.keys.sorted(), id: \.self) { key in
                            ShotFieldEditor(key: key, help: "", value: model.shotParamBinding(shot.id, key))
                        }
                    }
                }
                Section {
                    Button("Redesign This Shot") { model.redesign([shot.id]) }
                    Button("Redesign All Shots") { model.redesign() }
                } footer: {
                    Text("Asks \(model.settings.model(for: .planning)?.name ?? "the planning model") to draw it again. Your other edits stay.")
                }
            }
            .formStyle(.grouped)
        } else {
            ContentUnavailableView("Select a shot", systemImage: "rectangle.on.rectangle",
                                   description: Text("Pick a shot in the outline or the timeline to change what it shows."))
        }
    }
}

/// One shot field: a text field for words, a picker for framing, JSON for the rest.
struct ShotFieldEditor: View {
    let key: String
    let help: String
    @Binding var value: JSONValue?
    @State private var draft = ""
    @State private var bad = false

    var body: some View {
        if key == "framing" {
            Picker("Framing", selection: Binding(get: { value?.string ?? "auto" },
                                                 set: { value = $0 == "auto" ? nil : .string($0) })) {
                ForEach(["auto", "wide", "medium", "close"], id: \.self) { Text($0.capitalized).tag($0) }
            }
            .help(help)
        } else if case .bool(let b)? = value {
            Toggle(key.capitalized, isOn: Binding(get: { b }, set: { value = .bool($0) })).help(help)
        } else if value == nil || value?.string != nil {
            TextField(key.capitalized, text: Binding(get: { value?.string ?? "" },
                                                     set: { value = $0.isEmpty ? nil : .string($0) }),
                      prompt: Text(help.prefix(60)), axis: .vertical)
                .help(help)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text(key.capitalized).font(.callout)
                TextEditor(text: $draft)
                    .font(.system(size: 11, design: .monospaced))
                    .frame(minHeight: 70, maxHeight: 180)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(bad ? Color.red : Color.secondary.opacity(0.25)))
                    .onChange(of: draft) { _, d in
                        guard let data = d.data(using: .utf8), let v = try? JSONDecoder().decode(JSONValue.self, from: data) else {
                            bad = true; return
                        }
                        bad = false
                        if v != value { value = v }
                    }
                if !help.isEmpty { Text(help).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
            }
            .onAppear { draft = pretty(value) }
            .onChange(of: value) { _, v in if !bad, pretty(v) != draft { draft = pretty(v) } }
        }
    }

    func pretty(_ v: JSONValue?) -> String {
        guard let v else { return "" }
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? enc.encode(v)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
}

// MARK: - Review

struct ReviewPanel: View {
    @Bindable var model: AppModel
    var body: some View {
        List {
            Section("Checks") {
                ForEach(model.facelessChecks) { c in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: c.level == .ok ? "checkmark.circle.fill" : c.level == .warn ? "exclamationmark.triangle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(c.level == .ok ? .green : c.level == .warn ? .orange : .red)
                        Text(c.text)
                        Spacer()
                        if let id = c.shot {
                            Button("Show") { model.select(shot: id); model.stage = .pictures }.buttonStyle(.link)
                        }
                    }
                }
            }
            Section {
                Text("Play it through once in each shape before you export. Click a shot in the timeline to jump to it.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Deliver

struct DeliverPanel: View {
    @Bindable var model: AppModel

    var body: some View {
        Form {
            Section("Shapes") {
                ForEach([AspectPreset.landscape16x9, .portrait9x16, .square1x1, .portrait4x5], id: \.self) { a in
                    Toggle(a.label, isOn: Binding(
                        get: { model.project.exportFormats.contains(a) },
                        set: { on in
                            var f = model.project.exportFormats
                            if on { if !f.contains(a) { f.append(a) } } else { f.removeAll { $0 == a } }
                            if !f.isEmpty { model.project.formats = f }
                        }))
                }
            }
            Section {
                Button("Export \(model.project.exportFormats.map(\.shortLabel).joined(separator: " and "))") { model.exportFaceless() }
                    .keyboardShortcut("e")
                    .disabled(model.project.faceless?.voiceIsCurrent != true)
            } footer: {
                Text("Exports run in the background; follow them in Activity. Unchanged chapters are reused, so a small fix re-exports fast.")
            }
            let exports = model.facelessExports
            if !exports.isEmpty {
                Section("Exported") {
                    ForEach(exports, id: \.url) { e in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(e.aspect.label)
                                Text(e.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Play") { NSWorkspace.shared.open(e.url) }
                            Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([e.url]) }
                        }
                    }
                }
            }
            let moments = model.shortMoments
            if !moments.isEmpty {
                Section {
                    ForEach(moments) { m in
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.text.prefix(90) + (m.text.count > 90 ? "…" : "")).font(.callout).lineLimit(2)
                                Text("\(clock(m.start))–\(clock(m.end)) · \(Int(m.duration)) s").font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Preview") { model.playback?.seek(m.start); model.stage = .review }
                            Button("Make") { model.makeShort(m) }
                        }
                    }
                } header: { Text("Make Shorts") } footer: {
                    Text("Each Short reuses this voice, is cut again at a Short's pace, and exports as 9:16. It appears in the Library.")
                }
            }
            if let plan = model.project.faceless, plan.chapters.count > 1 {
                Section("YouTube chapters") {
                    let text = chapterList(plan)
                    Text(text).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    Button("Copy Chapters") {
                        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    func chapterList(_ plan: FacelessPlan) -> String {
        let t = plan.timings()
        return plan.shotsByChapter.enumerated().compactMap { ci, r in
            guard let f = r.first, f < t.count, ci < plan.chapters.count else { return nil }
            return "\(clock(ci == 0 ? 0 : t[f].start)) \(plan.chapters[ci].title)"
        }.joined(separator: "\n")
    }
}
