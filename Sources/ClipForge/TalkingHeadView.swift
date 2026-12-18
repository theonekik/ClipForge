import AVFoundation
import ClipForgeCore
import SwiftUI

/// Workspace for talking-head projects: graphics on the left, the footage with
/// its live captions and graphics in the middle, details on the right.
struct TalkingHeadWorkspace: View {
    @Bindable var model: AppModel

    private var fitted: Bool {
        guard let f = model.project.footage else { return false }
        let out = model.project.format
        return model.project.framing.fits(footage: CGSize(width: f.width, height: f.height),
                                          output: CGSize(width: out.width, height: out.height))
    }

    var body: some View {
        NavigationSplitView {
            BeatList(model: model)
                .navigationSplitViewColumnWidth(min: 230, ideal: 260, max: 340)
        } detail: {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    ZStack {
                        Color(nsColor: .underPageBackgroundColor)
                        if let playback = model.playback, let catalog = model.catalog {
                            OverlayPlayer(playback: playback, entry: catalog.entry("th-overlay"), root: catalog.root,
                                          params: TalkingHead.overlayParams(model.project), format: model.project.format,
                                          fitted: fitted, zooms: ZoomCurve(model.project.beats))
                                .aspectRatio(CGFloat(model.project.format.width) / CGFloat(model.project.format.height),
                                             contentMode: .fit)
                                .overlay { if model.showSafeArea { SafeAreaGuide(aspect: model.project.aspect) } }
                                .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
                                .padding(24)
                        }
                    }
                    Divider()
                    if let playback = model.playback { Transport(playback: playback, model: model) }
                }
                Divider()
                TalkingHeadInspector(model: model).frame(width: 330)
            }
        }
    }
}

// MARK: - Graphics list

struct BeatList: View {
    @Bindable var model: AppModel
    @State private var confirmReplace = false

    var body: some View {
        List(selection: $model.selectedBeat) {
            Section("Captions") {
                Label(model.project.captions.style.label, systemImage: "captions.bubble")
                    .foregroundStyle(model.project.captions.style == .off ? .secondary : .primary)
                    .onTapGesture { model.selectedBeat = nil }
            }
            Section("Graphics") {
                if model.project.beats.isEmpty {
                    Text("No graphics yet. Suggest some, or add one at the playhead.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(model.project.beats) { beat in
                    HStack(spacing: 10) {
                        Image(systemName: beat.kind.icon).foregroundStyle(Color.accentColor).frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(beat.headline.isEmpty ? beat.kind.label : beat.headline).lineLimit(1)
                            Text("\(beat.kind.label) · \(timecode(beat.start))–\(timecode(beat.end))")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    .tag(beat.id)
                    .contextMenu { Button("Delete", role: .destructive) { model.selectedBeat = beat.id; model.deleteSelectedBeat() } }
                }
            }
        }
        .onChange(of: model.selectedBeat) { _, id in
            if let beat = model.project.beats.first(where: { $0.id == id }) { model.playback?.seek(beat.start + 0.5) }
        }
        .onDeleteCommand { model.deleteSelectedBeat() }
        .confirmationDialog("Replace all \(model.project.beats.count) graphics with new suggestions?",
                            isPresented: $confirmReplace) {
            Button("Replace Graphics", role: .destructive) { Task { await model.suggestGraphics() } }
        } message: {
            Text("Your edits to the current graphics will be lost. Planning model: \(model.settings.model(for: .planning)?.name ?? "built-in rules").")
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                Button {
                    if model.project.beats.isEmpty { Task { await model.suggestGraphics() } } else { confirmReplace = true }
                } label: {
                    Label(model.busyStatus ?? "Suggest Graphics", systemImage: "wand.and.stars").frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .disabled(model.busyStatus != nil)
                HStack {
                    Menu {
                        ForEach(Beat.Kind.allCases, id: \.self) { kind in
                            Button(kind.label, systemImage: kind.icon) { model.addBeat(kind) }
                        }
                    } label: { Label("Add at Playhead", systemImage: "plus") }
                    .menuStyle(.borderlessButton).fixedSize()
                    Spacer()
                    Text("\(model.project.beats.count) graphics").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(10)
        }
    }
}

func timecode(_ t: Double) -> String {
    String(format: "%d:%04.1f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60))
}

// MARK: - Player with live overlay

/// The footage (aspect-filled into the output frame, as in the export) with
/// the overlay page on top, seeked to the player's time on every tick.
struct OverlayPlayer: NSViewRepresentable {
    let playback: Playback
    let entry: URL
    let root: URL
    let params: [String: JSONValue]
    let format: RenderFormat
    var fitted = false
    var zooms = ZoomCurve([])

    func makeNSView(context: Context) -> OverlayPlayerView {
        let view = OverlayPlayerView()
        view.playerLayer.player = playback.player
        return view
    }

    func updateNSView(_ view: OverlayPlayerView, context: Context) {
        if view.playerLayer.player !== playback.player { view.playerLayer.player = playback.player }
        playback.onTick = { [weak view] t in view?.seek(t) }
        view.setFitted(fitted, player: playback.player)
        view.zooms = zooms
        view.load(entry: entry, root: root, params: params, format: format, currentTime: playback.currentTime)
    }
}

/// The footage with the overlay frames (from the export renderer) on top.
final class OverlayPlayerView: NSView {
    let playerLayer = AVPlayerLayer()
    /// Blurred, enlarged copy behind the footage when it is fitted, as in the export.
    let backdropLayer = AVPlayerLayer()
    private let overlay = RenderedFrameView()
    private var currentTime: Double = 0
    var zooms = ZoomCurve([]) { didSet { applyZoom() } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.masksToBounds = true   // zoomed footage stays inside the frame
        layerUsesCoreImageFilters = true
        backdropLayer.videoGravity = .resizeAspectFill
        backdropLayer.isHidden = true
        layer?.addSublayer(backdropLayer)
        playerLayer.videoGravity = .resizeAspectFill
        layer?.addSublayer(playerLayer)
        addSubview(overlay)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        backdropLayer.frame = bounds
        if let blur = CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: bounds.height / 40]),
           let dim = CIFilter(name: "CIColorControls", parameters: [kCIInputBrightnessKey: -0.12, kCIInputSaturationKey: 0.9]) {
            backdropLayer.filters = [blur, dim]
        }
        CATransaction.commit()
        overlay.frame = bounds
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func setFitted(_ fitted: Bool, player: AVPlayer) {
        if backdropLayer.player !== player { backdropLayer.player = player }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        backdropLayer.isHidden = !fitted
        playerLayer.videoGravity = fitted ? .resizeAspect : .resizeAspectFill
        CATransaction.commit()
    }

    func load(entry: URL, root: URL, params: [String: JSONValue], format: RenderFormat, currentTime: Double) {
        self.currentTime = currentTime
        overlay.show(entry: entry, root: root, params: params, format: format, transparent: true, at: currentTime)
    }

    func seek(_ t: Double) {
        currentTime = t
        overlay.seek(t)
        applyZoom()
    }

    /// Scales the footage toward the face as the export does; the graphics
    /// layer stays put.
    private func applyZoom() {
        let k = zooms.scale(at: currentTime)
        let dy = (0.5 - ZoomCurve.focusFromTop) * bounds.height   // layer y runs up
        let t = CGAffineTransform(scaleX: k, y: k).concatenating(CGAffineTransform(translationX: 0, y: -(k - 1) * dy))
        CATransaction.begin(); CATransaction.setDisableActions(true)
        playerLayer.setAffineTransform(t)
        backdropLayer.setAffineTransform(t)
        CATransaction.commit()
    }
}

struct Transport: View {
    let playback: Playback
    @Bindable var model: AppModel
    @State private var scrub: Double?

    var body: some View {
        HStack(spacing: 12) {
            Button { playback.toggle() } label: {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill").frame(width: 18)
            }
            .keyboardShortcut(.space, modifiers: [])
            Text(timecode(scrub ?? playback.currentTime)).font(.callout.monospacedDigit()).frame(width: 56, alignment: .trailing)
            Slider(value: Binding(get: { scrub ?? playback.currentTime }, set: { scrub = $0; playback.seek($0) }),
                   in: 0...max(0.1, playback.duration)) { editing in if !editing { scrub = nil } }
            Text(timecode(playback.duration)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            Toggle("Safe area", isOn: $model.showSafeArea).toggleStyle(.checkbox)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
    }
}

// MARK: - Inspector

struct TalkingHeadInspector: View {
    @Bindable var model: AppModel
    @State private var editingLine: Int?
    @State private var draft = ""

    private func commit(_ line: TranscriptLines.Line) {
        model.project.footage?.replaceWords(line.range, with: draft)
        editingLine = nil
    }

    var body: some View {
        Form {
            if let i = model.selectedBeatIndex { beatSection(model.project.beats[i]) }
            else { captionsSection; transcriptSection }
            projectSection
        }
        .formStyle(.grouped)
        .id(model.selectedBeat)
    }

    private func beatSection(_ beat: Beat) -> some View {
        Section {
            if beat.kind == .zoom {
                LabeledContent("Zoom") {
                    HStack {
                        Slider(value: numberBinding(beat.id, "scale", default: 1.15), in: 1.05...1.4, step: 0.01)
                        Text(String(format: "%.0f%%", (beat.params["scale"]?.number ?? 1.15) * 100))
                            .font(.callout.monospacedDigit()).frame(width: 44, alignment: .trailing)
                    }
                }
            }
            if beat.kind == .checklist { ChecklistEditor(model: model, beatID: beat.id) }
            if beat.kind == .cover { CoverEditor(model: model, beatID: beat.id) }
            ForEach(beat.kind.fields, id: \.key) { field in
                if beat.kind == .stat && field.key == "value" {
                    TextField(field.label, value: numberBinding(beat.id, field.key), format: .number)
                } else {
                    TextField(field.label, text: textBinding(beat.id, field.key))
                }
            }
            LabeledContent("Starts") {
                HStack {
                    TextField("", value: model.beatBinding(beat.id, \.start, default: 0), format: .number.precision(.fractionLength(1)))
                        .frame(width: 60).multilineTextAlignment(.trailing)
                    Text("s").foregroundStyle(.secondary)
                    Button("Set to Playhead") {
                        model.beatBinding(beat.id, \.start, default: 0).wrappedValue = model.playback?.currentTime ?? 0
                    }
                }
            }
            LabeledContent("Duration") {
                HStack {
                    TextField("", value: model.beatBinding(beat.id, \.duration, default: 3), format: .number.precision(.fractionLength(1)))
                        .frame(width: 60).multilineTextAlignment(.trailing)
                    Text("s").foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("Play from Here") { model.playback?.seek(beat.start); model.playback?.toggle() }
                Spacer()
                Button("Delete", role: .destructive) { model.deleteSelectedBeat() }
            }
        } header: {
            Label(beat.kind.label, systemImage: beat.kind.icon)
        }
    }

    private func textBinding(_ id: Beat.ID, _ key: String) -> Binding<String> {
        let params = model.beatBinding(id, \.params, default: [:])
        return Binding(get: { params.wrappedValue[key]?.string ?? "" }, set: { params.wrappedValue[key] = .string($0) })
    }

    private func numberBinding(_ id: Beat.ID, _ key: String, default fallback: Double = 0) -> Binding<Double> {
        let params = model.beatBinding(id, \.params, default: [:])
        return Binding(get: { params.wrappedValue[key]?.number ?? fallback }, set: { params.wrappedValue[key] = .number($0) })
    }

    @ViewBuilder private var captionsSection: some View {
        Section("Captions") {
            Picker("Style", selection: $model.project.captions.style) {
                ForEach(CaptionSettings.Style.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            Picker("Position", selection: $model.project.captions.position) {
                ForEach(CaptionSettings.Position.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .disabled(model.project.captions.style == .off)
            Picker("Framing", selection: $model.project.framing) {
                ForEach(Framing.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            Picker("Motion", selection: $model.project.motion) {
                ForEach(MotionStyle.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .help("How every graphic moves: one style for the whole video")
        }
        Section("Cuts") {
            Picker("Camera", selection: Binding(get: { model.project.cutStyle }, set: { style in
                model.project.cutStyle = style
                if let f = model.project.footage { model.project.beats = TalkingHead.cuts(style, footage: f, keeping: model.project.beats) }
            })) {
                ForEach(CutStyle.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .help("Replaces the punch-in zooms with this style's camera moves")
            Toggle("Cut out long pauses", isOn: $model.project.tightenPauses)
                .help("Removes pauses over 0.6 s from the export. The preview still plays every pause.")
        }
    }

    @ViewBuilder private var transcriptSection: some View {
        if let footage = model.project.footage {
            Section {
                ForEach(Array(TranscriptLines.lines(footage.words).enumerated()), id: \.offset) { n, line in
                    if editingLine == n {
                        VStack(alignment: .trailing, spacing: 6) {
                            TextField("Line", text: $draft, axis: .vertical).lineLimit(1...5)
                                .onSubmit { commit(line) }
                            HStack {
                                Button("Cancel") { editingLine = nil }
                                Button("Save") { commit(line) }.keyboardShortcut(.defaultAction)
                            }
                        }
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Button { model.playback?.seek(line.start) } label: {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(timecode(line.start)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    Text(line.text).multilineTextAlignment(.leading)
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Button { draft = line.text; editingLine = n } label: { Image(systemName: "pencil") }
                                .buttonStyle(.borderless).help("Correct this line")
                        }
                    }
                }
            } header: {
                Text("Transcript · \(footage.words.count) words")
            } footer: {
                Text("Transcribed on this Mac. Click a line to jump there; use the pencil to correct words, which updates the captions.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var projectSection: some View {
        Section("Project") {
            TextField("Title", text: $model.project.title)
            ColorField(label: "Accent", hex: $model.project.style.accent)
            if let f = model.project.footage {
                LabeledContent("Footage", value: "\(f.originalName) · \(f.width)×\(f.height) · \(timecode(f.duration))")
            }
        }
    }
}

enum TranscriptLines {
    struct Line { let start: Double; let range: Range<Int>; let text: String }

    static func lines(_ words: [TimedWord]) -> [Line] {
        var out: [Line] = [], first = 0
        for (i, w) in words.enumerated() where w.text.last.map({ ".?!".contains($0) }) == true || i - first + 1 >= 18 || i == words.count - 1 {
            out.append(Line(start: words[first].start, range: first..<(i + 1),
                            text: words[first...i].map(\.text).joined(separator: " ")))
            first = i + 1
        }
        return out
    }
}

/// Checklist items: text, and when each one ticks ("Set" takes the playhead).
struct ChecklistEditor: View {
    @Bindable var model: AppModel
    let beatID: Beat.ID

    private var beat: Beat? { model.project.beats.first { $0.id == beatID } }

    var body: some View {
        let items = beat?.checklistItems ?? []
        ForEach(Array(items.enumerated()), id: \.offset) { i, item in
            HStack(spacing: 6) {
                TextField("Item \(i + 1)", text: Binding(get: { item.text }, set: { update(i, text: $0) }))
                Text(timecode(item.at)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Button("Set") { update(i, at: model.playback?.currentTime ?? item.at) }
                    .help("Tick this item at the playhead")
                Button { remove(i) } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
            }
        }
        Button("Add Item", systemImage: "plus") {
            let at = max(model.playback?.currentTime ?? 0, (items.last?.at ?? beat?.start ?? 0) + 0.5)
            write(items + [("New item", at)])
        }
    }

    private func update(_ i: Int, text: String? = nil, at: Double? = nil) {
        var items = beat?.checklistItems ?? []
        guard items.indices.contains(i) else { return }
        if let text { items[i].text = text }
        if let at { items[i].at = at }
        write(items)
    }

    private func remove(_ i: Int) {
        var items = beat?.checklistItems ?? []
        guard items.indices.contains(i) else { return }
        items.remove(at: i)
        write(items)
    }

    private func write(_ items: [(text: String, at: Double)]) {
        guard let b = model.project.beats.firstIndex(where: { $0.id == beatID }) else { return }
        let title = model.project.beats[b].params["title"]?.string ?? ""
        model.project.beats[b].params = Beat.checklistParams(title: title, items: items.sorted { $0.at < $1.at })
        // Keep the card up until a moment after the last item.
        if let last = items.map(\.at).max() {
            model.project.beats[b].duration = max(model.project.beats[b].duration, last + 2.5 - model.project.beats[b].start)
        }
    }
}

/// A cover scene's layout and content.
struct CoverEditor: View {
    @Bindable var model: AppModel
    let beatID: Beat.ID

    private var index: Int? { model.project.beats.firstIndex { $0.id == beatID } }
    private var beat: Beat? { index.map { model.project.beats[$0] } }
    private var now: Double { model.playback?.currentTime ?? beat?.start ?? 0 }

    var body: some View {
        let layout = beat?.coverLayout ?? .statement
        Picker("Layout", selection: Binding(get: { layout }, set: setLayout)) {
            ForEach(Beat.CoverLayout.allCases, id: \.self) { Text($0.label).tag($0) }
        }
        if layout != .statement { TextField("Title", text: text("title")) }
        switch layout {
        case .number:
            TextField("Value", value: number("value"), format: .number)
            HStack {
                TextField("Prefix", text: text("prefix"))
                TextField("Suffix", text: text("suffix"))
            }
            TextField("Label", text: text("label"))
            LabeledContent("Lands at") {
                HStack {
                    Text(timecode(beat?.params["at"]?.number ?? (beat?.start ?? 0) + 1.2)).monospacedDigit()
                    Button("Set to Playhead") { set("at", .number(now)) }
                }
            }
        case .compare, .steps:
            if layout == .compare { TextField("Unit (suffix)", text: text("suffix")) }
            let items = beat?.coverItems ?? []
            ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                HStack(spacing: 6) {
                    TextField(layout == .compare ? "Bar \(i + 1)" : "Step \(i + 1)",
                              text: Binding(get: { item.text }, set: { v in update { $0[i].text = v } }))
                    if layout == .compare {
                        TextField("Value", value: Binding(get: { item.value ?? 0 }, set: { v in update { $0[i].value = v } }),
                                  format: .number).frame(width: 64)
                    }
                    Text(timecode(item.at)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Button("Set") { let t = now; update { $0[i].at = t } }.help("Reveal this item at the playhead")
                    Button { update { $0.remove(at: i) } } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                }
            }
            if items.count < (layout == .compare ? 4 : 5) {
                Button("Add Item", systemImage: "plus") {
                    let at = max(now, (items.last?.at ?? beat?.start ?? 0) + 0.6)
                    update { $0.append((layout == .compare ? "Item" : "Next step", layout == .compare ? 10 : nil, at)) }
                }
            }
        case .statement:
            TextField("Text", text: text("text"), prompt: Text("Blank: the speaker's own words"), axis: .vertical)
            TextField("Highlight", text: Binding(
                get: { (beat?.params["highlight"]?.array ?? []).compactMap(\.string).joined(separator: ", ") },
                set: { v in set("highlight", .array(v.split(separator: ",").map { .string($0.trimmingCharacters(in: .whitespaces)) }
                    .filter { $0.string?.isEmpty == false })) }),
                prompt: Text("Words to colour, separated by commas"))
        }
    }

    private func set(_ key: String, _ value: JSONValue) {
        guard let i = index else { return }
        model.project.beats[i].params[key] = value
    }

    private func text(_ key: String) -> Binding<String> {
        Binding(get: { beat?.params[key]?.string ?? "" }, set: { set(key, .string($0)) })
    }

    private func number(_ key: String) -> Binding<Double> {
        Binding(get: { beat?.params[key]?.number ?? 0 }, set: { set(key, .number($0)) })
    }

    private func update(_ change: (inout [(text: String, value: Double?, at: Double)]) -> Void) {
        var items = beat?.coverItems ?? []
        change(&items)
        set("items", Beat.coverItemsParam(items.sorted { $0.at < $1.at }))
    }

    private func setLayout(_ layout: Beat.CoverLayout) {
        guard let b = beat else { return }
        set("layout", .string(layout.rawValue))
        switch layout {
        case .number where b.params["value"]?.number == nil:
            set("value", .number(42)); set("suffix", .string("%"))
        case .compare where b.coverItems.count < 2:
            set("items", Beat.coverItemsParam([("Before", 20, b.start + 1), ("After", 60, b.start + 2.2)]))
        case .steps where b.coverItems.count < 2:
            set("items", Beat.coverItemsParam([("First step", nil, b.start + 0.8), ("Second step", nil, b.start + 2),
                                               ("Third step", nil, b.start + 3.2)]))
        default: break
        }
    }
}
