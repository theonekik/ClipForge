import AVFoundation
import ClipForgeCore
import SwiftUI

// Faceless workspace, picture first. The video is the hero; everything else
// is a picture of the video (chapter thumbnails, a filmstrip) or a short panel
// for the current step. Text appears only where it is the work: the script,
// and the line a shot illustrates.

struct FacelessWorkspace: View {
    @Bindable var model: AppModel

    var body: some View {
        StudioSplit {
            ChapterRail(model: model)
                .navigationSplitViewColumnWidth(min: 200, ideal: 236, max: 300)
        } detail: {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if model.stage == .script {
                        ScriptStage(model: model)
                    } else {
                        FilmPlayerArea(model: model)
                        Filmstrip(model: model)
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
                .frame(width: 320)
            }
        }
        .task(id: thumbKey) { refreshThumbs() }
    }

    private var thumbKey: Int {
        var h = Hasher()
        h.combine(model.project.faceless?.shots); h.combine(model.project.faceless?.look)
        h.combine(model.project.faceless?.voiceTrack?.duration); h.combine(model.previewAspect)
        return h.finalize()
    }

    private func refreshThumbs() {
        guard let plan = model.project.faceless, let look = model.currentLook, let looks = model.looks,
              let catalog = model.catalog, let package = model.package else { return }
        model.thumbs.refresh(project: model.project, plan: plan, look: look, looks: looks, templates: catalog,
                             package: package, aspect: .landscape16x9, first: model.selectedShot)
    }
}

/// m:ss, for lengths and chapter times.
func clock(_ t: Double) -> String {
    let s = max(0, Int(t.rounded(.down)))
    return String(format: "%d:%02d", s / 60, s % 60)
}

// MARK: - Steps

/// The five steps as one segmented control in the toolbar, each with its state.
struct StagePicker: View {
    @Bindable var model: AppModel

    enum Status { case done, stale, todo, warn }

    func status(_ s: FacelessStage) -> Status {
        guard let plan = model.project.faceless else { return .todo }
        switch s {
        case .script: return plan.chapters.isEmpty ? .todo : .done
        case .voice: return plan.voiceTrack == nil ? .todo : plan.voiceIsCurrent ? .done : .stale
        case .pictures: return plan.shots.isEmpty ? .todo : plan.voiceIsCurrent ? .done : .stale
        case .review: return model.facelessChecks.isEmpty ? .done : .warn
        case .deliver: return model.facelessExports.isEmpty ? .todo : .done
        }
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(FacelessStage.allCases.enumerated()), id: \.element) { i, s in
                let on = model.stage == s
                Button { model.stage = s } label: {
                    HStack(spacing: 6) {
                        mark(status(s))
                        Text(s.label)
                    }
                    .font(.system(size: 12, weight: on ? .semibold : .regular))
                    .foregroundStyle(on ? Color.primary : Color.secondary)
                    .padding(.horizontal, 11).frame(height: 24)
                    .background {
                        if on { Capsule().fill(Color(nsColor: .controlBackgroundColor)).shadow(color: .black.opacity(0.15), radius: 1, y: 0.5) }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
                .help(help(s))
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.secondary.opacity(0.12)))
    }

    @ViewBuilder func mark(_ s: Status) -> some View {
        switch s {
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .stale: Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.orange)
        case .warn: Circle().fill(.orange).frame(width: 7, height: 7).frame(width: 13)
        case .todo: Circle().strokeBorder(.tertiary, lineWidth: 1.5).frame(width: 11, height: 11).frame(width: 13)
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

// MARK: - Chapters

/// The video's chapters as pictures: the first shot of each, its title and time.
struct ChapterRail: View {
    @Bindable var model: AppModel

    var body: some View {
        let plan = model.project.faceless
        let timings = plan?.timings() ?? []
        let ranges = plan?.shotsByChapter ?? []
        let current = model.selectedShotIndex.flatMap { i in ranges.firstIndex { $0.contains(i) } }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if let plan {
                    ForEach(Array(ranges.enumerated()), id: \.offset) { ci, range in
                        if let first = range.first, first < plan.shots.count {
                            Button {
                                model.select(shot: plan.shots[first].id)
                                if model.stage == .script { model.stage = .pictures }
                            } label: {
                                ChapterRow(number: ci + 1,
                                           title: ci < plan.chapters.count ? plan.chapters[ci].title : "Chapter \(ci + 1)",
                                           time: first < timings.count ? timings[first].start : 0,
                                           image: model.thumbs.images[plan.shots[first].id],
                                           selected: ci == current)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
        }
        .overlay {
            if plan?.shots.isEmpty ?? true {
                ContentUnavailableView("No chapters yet", systemImage: "film.stack",
                                       description: Text("Build the voice and shots from the script."))
            }
        }
    }
}

struct ChapterRow: View {
    let number: Int
    let title: String
    let time: Double
    let image: NSImage?
    let selected: Bool

    var body: some View {
        HStack(spacing: 10) {
            Thumb(image: image).frame(width: 76, height: 43)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 12, weight: .medium)).lineLimit(2)
                Text(clock(time)).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.accentColor.opacity(0.18) : .clear))
        .contentShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// A shot's picture, or a quiet placeholder while it renders.
struct Thumb: View {
    let image: NSImage?
    var body: some View {
        Rectangle().fill(Color.secondary.opacity(0.15))
            .overlay {
                if let image {
                    Image(nsImage: image).resizable().interpolation(.medium).aspectRatio(contentMode: .fill)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

// MARK: - Player

struct FilmPlayerArea: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Theme.stageDark
                if let playback = model.playback, let plan = model.project.faceless, let look = model.currentLook,
                   let looks = model.looks, let catalog = model.catalog, let package = model.package {
                    let aspect = model.previewAspect
                    let format = aspect.format(fps: model.project.fps)
                    FilmPlayer(model: model, playback: playback, plan: plan, look: look, looks: looks, catalog: catalog,
                               package: package, aspect: aspect, format: format)
                        .aspectRatio(CGFloat(format.width) / CGFloat(format.height), contentMode: .fit)
                        .overlay { if model.showSafeArea { SafeAreaGuide(aspect: aspect) } }
                        .padding(18)
                } else {
                    ContentUnavailableView {
                        Label("Nothing to play yet", systemImage: "play.rectangle")
                    } description: {
                        Text("Write the script, then build the voice and shots.")
                    } actions: {
                        Button("Open Script") { model.stage = .script }
                    }
                    .environment(\.colorScheme, .dark)
                }
            }
            if let playback = model.playback {
                PlayerBar(playback: playback, model: model)
            }
        }
        .overlay(alignment: .top) {
            if let pending = model.project.faceless?.pendingLook {
                PendingLookBanner(model: model, pending: pending).padding(.top, 10)
            }
        }
    }
}

/// Play, time, scrubber and shape: one quiet row under the picture.
struct PlayerBar: View {
    let playback: Playback
    @Bindable var model: AppModel
    @State private var scrub: Double?

    var body: some View {
        HStack(spacing: 12) {
            Button { playback.toggle() } label: {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 14)).frame(width: 24, height: 24)
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(.space, modifiers: [])
            .help("Play or pause (space)")
            Text(clock(scrub ?? playback.currentTime)).font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
                .frame(width: 38, alignment: .trailing)
            Slider(value: Binding(get: { scrub ?? playback.currentTime }, set: { scrub = $0; playback.seek($0) }),
                   in: 0...max(0.1, playback.duration)) { editing in if !editing { scrub = nil } }
                .controlSize(.small)
            Text(clock(playback.duration)).font(.system(size: 12).monospacedDigit()).foregroundStyle(.tertiary)
            Picker("Shape", selection: $model.previewAspect) {
                Image(systemName: "rectangle").tag(AspectPreset.landscape16x9).help("Preview 16:9")
                Image(systemName: "rectangle.portrait").tag(AspectPreset.portrait9x16).help("Preview 9:16")
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            Toggle(isOn: $model.showSafeArea) { Image(systemName: "rectangle.dashed") }
                .toggleStyle(.button).buttonStyle(.borderless).help("Show the safe area")
        }
        .padding(.horizontal, 14).frame(height: 40)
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
        view.loadFilm(page: looks.folder(look.id).appendingPathComponent(page), root: looks.servedRoot(look.id),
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
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        addSubview(captions)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() { super.layout(); captions.frame = bounds }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var lastLoad: (page: URL, root: URL, params: [String: JSONValue], format: RenderFormat)?
    private var reloads = 0

    func loadFilm(page: URL, root: URL, params: [String: JSONValue], format: RenderFormat, at t: Double) {
        lastLoad = (page, root, params, format)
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
                    reloads = 0
                } else if renderer.crashed, let l = lastLoad, reloads < 3 {
                    // WebKit dropped the page (memory pressure): bring it back
                    // with a fresh page process instead of staying black.
                    reloads += 1
                    rendering = false
                    self.renderer = nil
                    loadFilm(page: l.page, root: l.root, params: l.params, format: l.format, at: t)
                    return
                }
            }
            rendering = false
        }
    }
}

// MARK: - Filmstrip

/// Every shot as its picture, as wide as it plays, grouped by chapter.
struct Filmstrip: View {
    @Bindable var model: AppModel
    private let perSecond: CGFloat = 20
    private let height: CGFloat = 54
    private let gap: CGFloat = 2
    private let chapterGap: CGFloat = 10

    var body: some View {
        let plan = model.project.faceless
        let timings = plan?.timings() ?? []
        let ranges = (plan?.shotsByChapter ?? []).map { $0.filter { $0 < timings.count } }
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                ZStack(alignment: .topLeading) {
                    HStack(alignment: .top, spacing: chapterGap) {
                        if let plan {
                            ForEach(Array(ranges.enumerated()), id: \.offset) { ci, range in
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(ci < plan.chapters.count ? plan.chapters[ci].title : " ")
                                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                                        .lineLimit(1).frame(width: max(30, width(range, timings)), alignment: .leading)
                                    HStack(spacing: gap) {
                                        ForEach(range, id: \.self) { i in tile(plan.shots[i], index: i, width: tileWidth(timings[i])) }
                                    }
                                }
                            }
                        }
                    }
                    if let playback = model.playback, !timings.isEmpty {
                        Playhead(playback: playback, height: height + 4) { t in x(at: t, timings: timings, ranges: ranges) }
                            .offset(y: 15)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
            }
            .onChange(of: model.selectedShot) { _, id in
                if let id { withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) } }
            }
        }
        .frame(height: height + 40)
        .overlay(alignment: .top) { Divider() }
    }

    private func tileWidth(_ t: (start: Double, end: Double)) -> CGFloat { max(28, CGFloat(t.end - t.start) * perSecond) }
    private func width(_ r: [Int], _ timings: [(start: Double, end: Double)]) -> CGFloat {
        r.reduce(0) { $0 + tileWidth(timings[$1]) } + gap * CGFloat(max(0, r.count - 1))
    }

    /// Where time `t` sits in the strip (tiles have a minimum width and chapters a gap).
    private func x(at t: Double, timings: [(start: Double, end: Double)], ranges: [[Int]]) -> CGFloat {
        var x: CGFloat = 0
        for (ci, r) in ranges.enumerated() {
            let w = max(30, width(r, timings))
            if let last = r.last, t < timings[last].end || ci == ranges.count - 1 {
                var xi = x
                for i in r {
                    let tw = tileWidth(timings[i])
                    if t < timings[i].end || i == last {
                        let f = (t - timings[i].start) / max(0.01, timings[i].end - timings[i].start)
                        return xi + tw * CGFloat(min(1, max(0, f)))
                    }
                    xi += tw + gap
                }
            }
            x += w + chapterGap
        }
        return x
    }

    @ViewBuilder private func tile(_ shot: Shot, index: Int, width: CGFloat) -> some View {
        let selected = shot.id == model.selectedShot
        Thumb(image: model.thumbs.images[shot.id])
            .frame(width: width, height: height)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.accentColor, lineWidth: selected ? 2.5 : 0))
            .contentShape(Rectangle())
            .onTapGesture { model.select(shot: shot.id); if model.stage != .pictures { model.stage = .pictures } }
            .help(model.project.faceless?.words(of: index).map(\.text).joined(separator: " ") ?? "")
            .id(shot.id)
    }
}

private struct Playhead: View {
    let playback: Playback
    let height: CGFloat
    let x: (Double) -> CGFloat
    var body: some View {
        Capsule().fill(Color.red).frame(width: 2, height: height)
            .offset(x: x(playback.currentTime) - 1)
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
                .font(.system(size: 16))
                .lineSpacing(6)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 40).padding(.top, 28)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            Divider()
            HStack(spacing: 14) {
                Text("\(words) words · about \(clock(Double(words) / ScriptWriter.wordsPerMinute * 60))")
                    .font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                if changed { Button("Revert") { text = model.facelessScript } }
                Button(model.project.faceless?.voiceTrack == nil ? "Build Voice and Shots" : "Apply Changes") {
                    model.rebuildFaceless(script: text)
                    model.stage = .pictures
                }
                .buttonStyle(.primary)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(words == 0 || (!changed && model.project.faceless?.voiceIsCurrent == true))
                .help("Records the voice again where the words changed, then re-cuts and re-designs the shots")
            }
            .padding(.horizontal, 16).frame(height: 48)
        }
        .onAppear { if !loaded { text = model.facelessScript; loaded = true } }
        .onChange(of: model.project.faceless?.chapters) { _, _ in if !changed || text.isEmpty { text = model.facelessScript } }
    }
}

struct ScriptHelp: View {
    @Bindable var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PanelTitle("What works")
            Tip(icon: "bolt.fill", text: "Open with the most surprising fact or a sharp question.")
            Tip(icon: "text.alignleft", text: "Short sentences, one idea per paragraph.")
            Tip(icon: "number", text: "Say exact numbers. They count up on screen.")
            Tip(icon: "list.bullet.indent", text: "Start a chapter with ## Title. Chapters become YouTube chapters and Shorts.")
            Spacer()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PanelTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(size: 13, weight: .semibold)) }
}

struct Tip: View {
    let icon: String
    let text: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon).foregroundStyle(Color.accentColor).frame(width: 16)
            Text(text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Sound (voice step)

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
                VoicePicker(model: model, choice: $model.project.voice)
                if model.project.faceless?.voiceIsCurrent == false || model.project.faceless?.voiceTrack?.voice != model.project.voice {
                    Button("Record Voice Again") { model.rebuildFaceless() }
                }
            }
            Section("Captions") {
                Picker("Style", selection: $model.project.captions.style) {
                    ForEach(CaptionSettings.Style.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            }
            Section("Music") {
                Picker("Mood", selection: music) {
                    Text("None").tag("none")
                    ForEach(MusicBed.Mood.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0.rawValue) }
                    if music.wrappedValue == "file" { Text("A music file").tag("file") }
                }
                if model.project.faceless?.sound.music != nil {
                    Slider(value: Binding(get: { model.project.faceless?.sound.musicLevel ?? -18 },
                                          set: { model.project.faceless?.sound.musicLevel = $0 }), in: -30 ... -8) {
                        Text("Level")
                    }
                }
            }
            Section("Sound design") {
                Picker("Effects", selection: Binding(
                    get: { model.project.faceless?.sound.effects == false ? "off" : model.project.faceless?.sound.design?.rawValue ?? "look" },
                    set: { v in
                        model.project.faceless?.sound.effects = v != "off"
                        model.project.faceless?.sound.design = SoundDesign(rawValue: v)
                    })) {
                    Text("Off").tag("off")
                    Text("The look's own").tag("look")
                    ForEach(SoundDesign.allCases, id: \.self) { Text($0.label).tag($0.rawValue) }
                }
                if let d = model.project.faceless?.sound.design, model.project.faceless?.sound.effects != false {
                    Text(d.detail).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Shot inspector

struct ShotInspector: View {
    @Bindable var model: AppModel
    @State private var showAll = false

    var body: some View {
        if let i = model.selectedShotIndex, let plan = model.project.faceless {
            let shot = plan.shots[i]
            let t = plan.timings()
            let fields = model.currentLook?.shotFields ?? [:]
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Shot \(i + 1)").font(.system(size: 15, weight: .semibold))
                        Spacer()
                        if i < t.count {
                            Text("\(clock(t[i].start)) · \(String(format: "%.1f s", t[i].end - t[i].start))")
                                .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    Text("“" + plan.words(of: i).map(\.text).joined(separator: " ") + "”")
                        .font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(5)
                        .fixedSize(horizontal: false, vertical: true)

                    if shot.template == nil {
                        ForEach(choiceFields(fields), id: \.key) { f in
                            ChoiceRow(title: f.key, options: f.options, value: model.shotParamBinding(shot.id, f.key))
                        }
                        if case .array(let cast)? = shot.params["cast"], !cast.isEmpty {
                            FieldBlock(title: "Cast") { CastChips(cast: cast) }
                        }
                        FieldBlock(title: "Pop-ins") { PopInList(value: model.shotParamBinding(shot.id, "overlays")) }
                    }

                    DisclosureGroup("All fields", isExpanded: $showAll) {
                        VStack(alignment: .leading, spacing: 10) {
                            let keys = (shot.template == nil ? Array(fields.keys) : Array(shot.params.keys)).filter { $0 != "text" }.sorted()
                            ForEach(keys, id: \.self) { key in
                                ShotFieldEditor(key: key, help: fields[key] ?? "", value: model.shotParamBinding(shot.id, key))
                            }
                        }
                        .padding(.top, 8)
                    }
                    .font(.system(size: 12))

                    HStack {
                        Button("Redesign Shot") { model.redesign([shot.id]) }
                        Button("Redesign All") { model.redesign() }
                    }
                    .help("Asks \(model.settings.model(for: .planning)?.name ?? "the planning model") to draw it again")
                }
                .padding(18)
            }
        } else {
            ContentUnavailableView("Pick a shot", systemImage: "photo.on.rectangle",
                                   description: Text("Click a picture in the filmstrip."))
        }
    }

    struct Choice { let key: String; let options: [String] }

    /// Fields whose description lists their values become pickers.
    func choiceFields(_ fields: [String: String]) -> [Choice] {
        var out: [Choice] = []
        for (k, help) in fields where k != "cast" && k != "overlays" && k != "text" {
            if k == "framing" { out.append(Choice(key: k, options: ["wide", "medium", "close"])); continue }
            guard let r = help.range(of: "one of:") ?? help.range(of: "one of ") else { continue }
            let list = help[r.upperBound...].split(whereSeparator: { "(.;".contains($0) }).first.map(String.init) ?? ""
            let opts = list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces.union(.init(charactersIn: "\"'|"))) }
                .filter { !$0.isEmpty && $0.count < 18 && !$0.contains(" ") }
            if opts.count >= 2 { out.append(Choice(key: k, options: opts)) }
        }
        return out.sorted { $0.key < $1.key }
    }
}

struct FieldBlock<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.capitalized).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            content
        }
    }
}

/// A field with a few allowed values: segmented when short, a menu otherwise.
struct ChoiceRow: View {
    let title: String
    let options: [String]
    @Binding var value: JSONValue?

    var body: some View {
        FieldBlock(title: title) {
            let sel = Binding<String>(get: { value?.string ?? "auto" }, set: { value = $0 == "auto" ? nil : .string($0) })
            if options.count <= 3 {
                Picker(title, selection: sel) {
                    Text("Auto").tag("auto")
                    ForEach(options, id: \.self) { Text($0.capitalized).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
            } else {
                Picker(title, selection: sel) {
                    Text("Auto").tag("auto")
                    ForEach(options, id: \.self) { Text($0.capitalized).tag($0) }
                }
                .labelsHidden().fixedSize()
            }
        }
    }
}

struct CastChips: View {
    let cast: [JSONValue]
    var body: some View {
        FlowRow(spacing: 6) {
            ForEach(Array(cast.enumerated()), id: \.offset) { _, m in
                if case .object(let o) = m {
                    HStack(spacing: 5) {
                        Image(systemName: "person.fill").foregroundStyle(Color.accentColor)
                        Text((o["who"]?.string ?? o["role"]?.string ?? "someone").capitalized).lineLimit(1)
                        if let pose = o["pose"]?.string { Text(pose).foregroundStyle(.secondary) }
                    }
                    .font(.system(size: 11))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Capsule().fill(Color.secondary.opacity(0.12)))
                }
            }
        }
    }
}

/// Lays children out in rows, wrapping when a row is full.
struct FlowRow: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 300
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0, x + size.width > w { x = 0; y += row + spacing; row = 0 }
            x += size.width + spacing; row = max(row, size.height)
        }
        return CGSize(width: w, height: y + row)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += row + spacing; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += size.width + spacing; row = max(row, size.height)
        }
    }
}

/// Pop-ins as editable rows: an icon for the kind, the words, and the word it pops on.
struct PopInList: View {
    @Binding var value: JSONValue?

    static func icon(_ kind: String) -> String {
        switch kind {
        case "tag", "label": "tag"
        case "stamp": "seal"
        case "bubble", "speech": "bubble.left"
        case "think": "cloud"
        case "bigword", "title": "textformat.size"
        case "counter", "number": "number"
        case "icon": "star"
        case "list": "list.bullet"
        default: "sparkles"
        }
    }

    var body: some View {
        let items = value?.array ?? []
        VStack(spacing: 6) {
            if items.isEmpty {
                Text("None").font(.system(size: 12)).foregroundStyle(.tertiary).frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                if case .object(let d) = item {
                    HStack(spacing: 8) {
                        Image(systemName: Self.icon(d["kind"]?.string ?? "")).frame(width: 18).foregroundStyle(Color.accentColor)
                            .help(d["kind"]?.string ?? "")
                        TextField("", text: Binding(get: { Self.label(d) }, set: { new in update(i) { Self.setLabel(&$0, new) } }))
                            .textFieldStyle(.plain).font(.system(size: 12))
                        if let w = d["word"]?.string {
                            Text(w).font(.system(size: 10)).foregroundStyle(.secondary)
                                .padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(Color.secondary.opacity(0.12)))
                                .help("Pops in on this word")
                        }
                        Button { remove(i) } label: { Image(systemName: "xmark") }
                            .buttonStyle(.borderless).foregroundStyle(.tertiary).help("Remove")
                    }
                    .padding(.horizontal, 8).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
                }
            }
        }
    }

    static func label(_ d: [String: JSONValue]) -> String {
        if let t = d["text"]?.string { return t }
        if let v = d["value"] {
            if let s = v.string { return s }
            if case .number(let n) = v { return String(format: "%g", n) }
        }
        return d["icon"]?.string ?? ""
    }

    static func setLabel(_ o: inout [String: JSONValue], _ new: String) {
        if o["text"] != nil || (o["value"] == nil && o["icon"] == nil) { o["text"] = .string(new) }
        else if o["value"] != nil { o["value"] = Double(new).map(JSONValue.number) ?? .string(new) }
        else { o["icon"] = .string(new) }
    }

    private func update(_ i: Int, _ change: (inout [String: JSONValue]) -> Void) {
        guard var items = value?.array, i < items.count, case .object(var o) = items[i] else { return }
        change(&o); items[i] = .object(o); value = .array(items)
    }

    private func remove(_ i: Int) {
        guard var items = value?.array, i < items.count else { return }
        items.remove(at: i); value = .array(items)
    }
}

/// One shot field for "All fields": a toggle, a text field or JSON.
struct ShotFieldEditor: View {
    let key: String
    let help: String
    @Binding var value: JSONValue?
    @State private var draft = ""
    @State private var bad = false

    var body: some View {
        if case .bool(let b)? = value {
            Toggle(key.capitalized, isOn: Binding(get: { b }, set: { value = .bool($0) })).help(help)
        } else if value == nil || value?.string != nil {
            VStack(alignment: .leading, spacing: 3) {
                Text(key.capitalized).font(.system(size: 11)).foregroundStyle(.secondary)
                TextField("", text: Binding(get: { value?.string ?? "" }, set: { value = $0.isEmpty ? nil : .string($0) }),
                          prompt: Text("Auto"), axis: .vertical)
                    .textFieldStyle(.roundedBorder)
            }
            .help(help)
        } else {
            VStack(alignment: .leading, spacing: 3) {
                Text(key.capitalized).font(.system(size: 11)).foregroundStyle(.secondary)
                TextEditor(text: $draft)
                    .font(.system(size: 11, design: .monospaced))
                    .frame(minHeight: 60, maxHeight: 160)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(bad ? Color.red : Color.secondary.opacity(0.25)))
                    .onChange(of: draft) { _, d in
                        guard let data = d.data(using: .utf8), let v = try? JSONDecoder().decode(JSONValue.self, from: data) else {
                            bad = true; return
                        }
                        bad = false
                        if v != value { value = v }
                    }
            }
            .help(help)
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
        let checks = model.facelessChecks
        let stats = model.reviewStats
        let groups = AppModel.Check.Group.allCases.compactMap { g -> (AppModel.Check.Group, [AppModel.Check])? in
            let c = checks.filter { $0.group == g }
            return c.isEmpty ? nil : (g, c)
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    Image(systemName: checks.isEmpty ? "checkmark.seal.fill" : "exclamationmark.circle.fill")
                        .font(.system(size: 26)).foregroundStyle(checks.isEmpty ? .green : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(checks.isEmpty ? "Ready to export" : "\(groups.count) thing\(groups.count == 1 ? "" : "s") to look at")
                            .font(.system(size: 15, weight: .semibold))
                        Text(checks.isEmpty ? "Play it once in each shape first." : "None of these stop an export.")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow {
                        Metric(value: clock(stats.length), label: "Length")
                        Metric(value: "\(stats.shots)", label: "Shots")
                    }
                    GridRow {
                        Metric(value: String(format: "%.0f%%", stats.popinShare * 100), label: "With pop-ins")
                        Metric(value: String(format: "%.0f%%", stats.heard * 100), label: "Words timed")
                    }
                }
                ForEach(groups, id: \.0) { g, items in IssueGroup(group: g, items: items, model: model) }
            }
            .padding(18)
        }
    }
}

struct Metric: View {
    let value: String
    let label: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 17, weight: .semibold).monospacedDigit())
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
    }
}

struct IssueGroup: View {
    let group: AppModel.Check.Group
    let items: [AppModel.Check]
    @Bindable var model: AppModel
    @State private var open = false

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(items.prefix(30)) { c in
                    Button { if let id = c.shot { model.select(shot: id) } } label: {
                        HStack(spacing: 8) {
                            if let id = c.shot { Thumb(image: model.thumbs.images[id]).frame(width: 44, height: 25) }
                            Text(c.text).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if items.count > 30 { Text("and \(items.count - 30) more").font(.system(size: 11)).foregroundStyle(.tertiary) }
            }
            .padding(.top, 6)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: group.icon).foregroundStyle(.orange).frame(width: 18)
                Text(group.rawValue).font(.system(size: 13, weight: .medium))
                Spacer()
                Text("\(items.count)").font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .padding(.horizontal, 7).padding(.vertical, 2).background(Capsule().fill(Color.orange.opacity(0.18)))
            }
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } }
        }
    }
}

// MARK: - Deliver

struct DeliverPanel: View {
    @Bindable var model: AppModel
    @State private var showChapters = false

    var body: some View {
        let exports = model.facelessExports
        let poster = model.project.faceless?.shots.first.flatMap { model.thumbs.images[$0.id] }
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 10) {
                    ForEach([AspectPreset.landscape16x9, .portrait9x16], id: \.self) { a in
                        FormatCard(aspect: a, on: model.project.exportFormats.contains(a),
                                   exported: exports.first { $0.aspect == a }?.date, image: poster) {
                            var f = model.project.exportFormats
                            if f.contains(a) { if f.count > 1 { f.removeAll { $0 == a } } } else { f.append(a) }
                            model.project.formats = f
                        }
                    }
                }
                Button { model.exportFaceless() } label: {
                    Text("Export \(model.project.exportFormats.map(\.shortLabel).joined(separator: " + "))").frame(maxWidth: .infinity)
                }
                .buttonStyle(.primaryLarge)
                .disabled(model.project.faceless?.voiceIsCurrent != true)
                if !exports.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(exports, id: \.url) { e in
                            Button { NSWorkspace.shared.open(e.url) } label: { Label(e.aspect.shortLabel, systemImage: "play.fill") }
                        }
                        Spacer()
                        Button { NSWorkspace.shared.activateFileViewerSelecting(exports.map(\.url)) } label: { Image(systemName: "folder") }
                            .help("Show in Finder")
                    }
                    .controlSize(.small)
                }

                Divider()
                StillsSection(model: model, carousel: false, ready: !exports.isEmpty)
                StillsSection(model: model, carousel: true, ready: !exports.isEmpty)

                let moments = model.shortMoments
                if !moments.isEmpty {
                    Divider()
                    PanelTitle("Shorts from this video")
                    ForEach(moments) { m in ShortCard(moment: m, model: model) }
                }

                if let plan = model.project.faceless, plan.chapters.count > 1 {
                    Divider()
                    DisclosureGroup("YouTube chapters", isExpanded: $showChapters) {
                        let text = chapterList(plan)
                        VStack(alignment: .leading, spacing: 8) {
                            Text(text).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                            Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }
                                .controlSize(.small)
                        }
                        .padding(.top, 6)
                    }
                    .font(.system(size: 13, weight: .medium))
                }
            }
            .padding(18)
        }
    }

    func chapterList(_ plan: FacelessPlan) -> String {
        let t = plan.timings()
        return plan.shotsByChapter.enumerated().compactMap { ci, r in
            guard let f = r.first, f < t.count, ci < plan.chapters.count else { return nil }
            return "\(clock(ci == 0 ? 0 : t[f].start)) \(plan.chapters[ci].title)"
        }.joined(separator: "\n")
    }
}

struct FormatCard: View {
    let aspect: AspectPreset
    let on: Bool
    let exported: Date?
    let image: NSImage?
    let toggle: () -> Void

    var body: some View {
        let portrait = aspect == .portrait9x16
        Button(action: toggle) {
            VStack(spacing: 6) {
                Thumb(image: image).frame(width: portrait ? 38 : 96, height: portrait ? 68 : 54)
                    .frame(height: 70)
                    .saturation(on ? 1 : 0).opacity(on ? 1 : 0.45)
                Text(portrait ? "Shorts 9:16" : "YouTube 16:9").font(.system(size: 12, weight: .medium))
                Text(exported.map { "Exported " + $0.formatted(.relative(presentation: .named)) } ?? (on ? "Will export" : "Off"))
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(on ? Color.accentColor : .clear, lineWidth: 2))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }
}

struct ShortCard: View {
    let moment: ShortsMaker.Moment
    @Bindable var model: AppModel

    var body: some View {
        let shot = shotAt(moment.start)
        HStack(spacing: 10) {
            Thumb(image: shot.flatMap { model.thumbs.images[$0] }).frame(width: 36, height: 64)
            VStack(alignment: .leading, spacing: 3) {
                Text(moment.title).font(.system(size: 12, weight: .medium)).lineLimit(2)
                Text("\(clock(moment.start)) · \(Int(moment.duration)) s").font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Make") { model.makeShort(moment) }.controlSize(.small)
        }
        .contentShape(Rectangle())
        .onTapGesture { if let s = shot { model.select(shot: s) } else { model.playback?.seek(moment.start) } }
        .help(moment.text)
    }

    private func shotAt(_ t: Double) -> Shot.ID? {
        guard let plan = model.project.faceless else { return nil }
        return plan.timings().lastIndex { $0.start <= t + 0.05 }.map { plan.shots[$0].id }
    }
}

/// Says plainly which look the video is using while its chosen look is built,
/// or why the chosen look couldn't be built.
struct PendingLookBanner: View {
    @Bindable var model: AppModel
    let pending: FacelessPlan.PendingLook

    var body: some View {
        let current = model.currentLook?.name ?? "the default look"
        HStack(spacing: 10) {
            switch pending.state {
            case .building:
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Building \(pending.styleName)…").font(.callout.weight(.semibold))
                    Text("Showing \(current) until it's ready. It switches by itself.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let detail = model.pendingLookJob?.detail {
                        Text(detail).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                    }
                }
                Button("Stop") { model.dismissPendingLook() }.controlSize(.small)
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Couldn't build \(pending.styleName). Still using \(current).")
                        .font(.callout.weight(.semibold))
                    if let m = pending.message {
                        Text(m).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Button("Try Again") { model.retryPendingLook() }.controlSize(.small)
                Button("Keep \(current)") { model.dismissPendingLook() }.controlSize(.small)
            case .ready:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("\(pending.styleName) is ready.").font(.callout.weight(.semibold))
                Button("Use It") { model.applyReadyLook() }.controlSize(.small)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .frame(maxWidth: 560, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
    }
}

/// Thumbnails or carousel slides for this video: a strip of pictures and a button to make them.
struct StillsSection: View {
    @Bindable var model: AppModel
    let carousel: Bool
    /// The pictures come from the finished film, so this waits for an export.
    var ready = true

    var body: some View {
        let urls = model.stills(carousel: carousel)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                PanelTitle(carousel ? "Instagram carousel" : "YouTube thumbnails")
                Spacer()
                if carousel {
                    Menu(urls.isEmpty ? "Make" : "Remake") {
                        Button("Moving Slides (video, with music)") { model.makeStills(carousel: true, live: true) }
                        Button("Still Slides (pictures)") { model.makeStills(carousel: true) }
                    }
                    .menuStyle(.button).buttonStyle(.soft).fixedSize()
                    .disabled(!ready)
                } else {
                    Button(urls.isEmpty ? "Make" : "Remake") { model.makeStills(carousel: carousel) }
                        .buttonStyle(.soft).controlSize(.small)
                        .disabled(!ready)
                }
            }
            if carousel, model.liveCarouselMade() {
                Button { if let u = urls.first { NSWorkspace.shared.activateFileViewerSelecting([u.deletingLastPathComponent()]) } } label: {
                    Label("Moving slides made: 4 s loops with music. Show in Finder", systemImage: "play.rectangle.on.rectangle")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain).foregroundStyle(Theme.ember)
            }
            if urls.isEmpty {
                Text((carousel ? "6 to 8 swipeable slides that tell the video's story, 4:5."
                               : "Three options with a few big words over the strongest moments.")
                     + (ready ? "" : " Export the video first."))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(urls, id: \.self) { u in
                            Button { NSWorkspace.shared.open(u) } label: {
                                PosterImage(url: u, symbol: "photo", maxPixels: 256)
                                    .id("\(u.path)#\(model.stillsVersion)")
                                    .frame(width: carousel ? 72 : 128, height: carousel ? 90 : 72)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.card)
                            .contextMenu { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([u]) } }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }
}
