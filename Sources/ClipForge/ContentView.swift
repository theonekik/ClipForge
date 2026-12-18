import ClipForgeCore
import SwiftUI

struct ContentView: View {
    @Bindable var model: AppModel

    private var exportDialogTitle: String {
        let p = model.project.faceless?.pendingLook
        return p?.state == .failed ? "\(p!.styleName) couldn't be built" : "\(p?.styleName ?? "The new look") isn't ready yet"
    }

    var body: some View {
        HStack(spacing: 0) {
            SideRail(model: model)
            Divider().opacity(0.4)
            page
        }
        .studioSurface()
        .overlay(alignment: .bottom) {
            if let n = model.notice {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle").foregroundStyle(Theme.lavender)
                    Text(n).font(.callout).lineLimit(2)
                    Button { model.notice = nil } label: { Image(systemName: "xmark").font(.caption.weight(.bold)) }.buttonStyle(.plain)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule()).overlay(Capsule().strokeBorder(Theme.border))
                .padding(.bottom, 18)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Theme.quick, value: model.notice)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .navigationTitle(model.page != .video || model.package == nil ? "ClipForge Studio" : model.project.title)
        .navigationSubtitle(model.page != .video || model.package == nil ? "" : subtitle)
        .toolbar { if model.package != nil, model.page == .video { toolbar } }
        .modifier(Sheets(model: model, exportDialogTitle: exportDialogTitle))
    }

    @ViewBuilder private var page: some View {
        Group {
            if model.page == .styles {
                StylesPage(model: model)
            } else if model.page == .projects {
                HomeView(model: model, allProjects: true)
            } else if model.package == nil || model.page == .home {
                HomeView(model: model)
            } else if model.project.kind == .faceless {
                FacelessWorkspace(model: model)
            } else if model.project.kind == .talkingHead {
                TalkingHeadWorkspace(model: model)
            } else {
                StudioSplit(width: 250) {
                    SceneList(model: model)
                        .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 340)
                } detail: {
                    HStack(spacing: 0) {
                        PreviewPane(model: model)
                        Divider()
                        Inspector(model: model)
                            .frame(width: 330)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct Sheets: ViewModifier {
    @Bindable var model: AppModel
    let exportDialogTitle: String

    func body(content: Content) -> some View {
        content
        .sheet(isPresented: $model.showNewVideo) { NewVideoView(model: model).studioSurface() }
        .sheet(isPresented: $model.showLooks) { LooksSheet(model: model).studioSurface() }
        .sheet(isPresented: $model.showCleanup) { CleanupSheet(model: model).studioSurface() }
        .sheet(isPresented: $model.showUsage) { UsageSheet(model: model).studioSurface() }
        .confirmationDialog(exportDialogTitle, isPresented: $model.confirmExportBeforeLook) {
            Button("Export in \(model.currentLook?.name ?? "Current Look")") { model.exportFaceless(anyway: true) }
            Button("Wait", role: .cancel) {}
        } message: {
            Text("This video is still in \(model.currentLook?.name ?? "its first look"). It switches when the new look is ready.")
        }
        .alert("ClipForge Studio", isPresented: Binding(get: { model.errorMessage != nil },
                                                  set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
    }
}

extension ContentView {
    private var subtitle: String {
        if model.project.kind == .faceless {
            let length = model.project.faceless?.voiceTrack == nil ? "" : " · " + clock(model.project.faceless?.duration ?? 0)
            return (model.currentLook?.name ?? "Faceless") + length
        }
        let skill = model.project.kind == .faceless ? "Faceless · \(model.currentLook?.name ?? "")"
            : model.currentSkill?.name ?? (model.project.kind == .talkingHead ? "Talking head" : "Explainer")
        return "\(skill) · \(model.package?.url.deletingLastPathComponent().lastPathComponent ?? "")"
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if model.project.kind == .faceless {
            ToolbarItem(placement: .principal) { StagePicker(model: model) }
        } else {
        ToolbarItem(placement: .principal) {
            Picker("Format", selection: $model.project.aspect) {
                ForEach(AspectPreset.allCases) { Text($0.shortLabel).tag($0) }
            }
            .pickerStyle(.segmented)
            .help("Output format")
        }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if model.project.kind == .explainer {
            VoicePicker(model: model, choice: $model.project.voice)

            Button {
                Task { await model.narrateAll() }
            } label: {
                Label(model.staleNarrationCount > 0 ? "Narrate (\(model.staleNarrationCount))" : "Narrated",
                      systemImage: "waveform")
            }
            .disabled(model.staleNarrationCount == 0 || !model.narrating.isEmpty)
            .help("Generate narration for scenes whose script or voice changed")

            if let p = model.reviewProgress {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(p).font(.caption).foregroundStyle(.secondary)
                    Button("Cancel", systemImage: "xmark.circle.fill") { model.cancelReview() }.labelStyle(.iconOnly)
                }
            } else {
                Button { model.reviewFrames() } label: { Label("Review", systemImage: "eye") }
                    .help("Ask the vision model to check every scene's frame: \(model.settings.model(for: .vision)?.name ?? "none set")")
            }
            }

            if model.project.kind == .faceless {
                Button { model.showLooks = true } label: { Label("Look", systemImage: "paintpalette") }
                    .help("Change the look, or make a new one in Studio")
            }
            ActivityButton(activity: model.activity)
            if model.project.kind == .faceless {
                Button { model.exportFaceless() } label: { Label("Export", systemImage: "square.and.arrow.up") }
                    .help("Export every shape in the background")
                    .keyboardShortcut("e")
                    .disabled(model.project.faceless?.voiceIsCurrent != true)
            } else if let p = model.exportProgress {
                HStack(spacing: 8) {
                    ProgressView(value: p.fraction).frame(width: 110)
                    Text(p.message).font(.caption).foregroundStyle(.secondary).frame(width: 130, alignment: .leading)
                    Button("Cancel", systemImage: "xmark.circle.fill") { model.cancelExport() }
                        .labelStyle(.iconOnly)
                }
            } else {
                Button { model.export() } label: { Label("Export", systemImage: "square.and.arrow.up") }
                    .keyboardShortcut("e")
                    .help("Render the video to MP4")
                if model.lastExport != nil {
                    Button { model.revealLastExport() } label: { Label("Show export", systemImage: "folder") }
                        .help("Show the last export in Finder")
                }
            }
        }
    }
}

/// The narration voice: every ready engine's voices, grouped by engine.
struct VoiceMenu: View {
    @Bindable var model: AppModel

    var body: some View {
        Menu {
            ForEach(model.settings.speechEngines.filter(\.isReady)) { engine in
                Section(engine.name) {
                    let voices = model.engineVoices[engine.id] ?? []
                    if voices.isEmpty || engine.defaultVoice != nil {
                        item(VoiceChoice(engine: engine.id), "\(engine.defaultVoice ?? "Default voice") (default)")
                    }
                    ForEach(voices.filter { $0 != engine.defaultVoice }, id: \.self) { v in
                        item(VoiceChoice(engine: engine.id, voice: v), v)
                    }
                }
            }
            Divider()
            SettingsLink { Text("Speech Engines…") }
        } label: {
            Label(model.project.voice.label(in: model.settings), systemImage: "person.wave.2")
                .labelStyle(.titleAndIcon)
        }
        .frame(minWidth: 200)
        .help("Narration voice. If it fails, ClipForge falls back to: \(model.settings.speechFallbacks.joined(separator: " → "))")
    }

    private func item(_ choice: VoiceChoice, _ title: String) -> some View {
        Button { model.project.voice = choice } label: {
            if choice == model.project.voice { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }
}

// MARK: - Scene list

struct SceneList: View {
    @Bindable var model: AppModel

    var body: some View {
        List(selection: $model.selection) {
            ForEach(Array(model.project.scenes.enumerated()), id: \.element.id) { index, scene in
                SceneRow(index: index + 1, scene: scene,
                         name: model.catalog?.manifest(scene.template)?.name ?? scene.template,
                         headline: model.headline(of: scene),
                         narrationCurrent: scene.narrationIsCurrent(voice: model.project.voice),
                         isNarrating: model.narrating.contains(scene.id),
                         review: model.reviews[scene.id])
                    .tag(scene.id)
                    .contextMenu {
                        Button("Delete Scene", role: .destructive) { model.selection = scene.id; model.deleteSelected() }
                    }
            }
            .onMove { model.move(from: $0, to: $1) }
        }
        .onDeleteCommand { model.deleteSelected() }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Menu {
                    ForEach(model.catalog?.sceneManifests ?? []) { m in
                        Button(m.name) { model.addScene(template: m.id) }
                    }
                } label: { Label("Add Scene", systemImage: "plus") }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Spacer()
                Text(totalDuration).font(.caption).foregroundStyle(.secondary)
            }
            .padding(10)
        }
    }

    private var totalDuration: String {
        let narrated = model.project.scenes.compactMap(\.narration).reduce(0) {
            $0 + $1.duration + ExportPipeline.narrationLead + ExportPipeline.narrationTail
        }
        return narrated > 0 ? String(format: "≈ %.0f s narrated", narrated) : "\(model.project.scenes.count) scenes"
    }
}

struct SceneRow: View {
    let index: Int
    let scene: VideoScene
    let name: String
    let headline: String
    let narrationCurrent: Bool
    let isNarrating: Bool
    let review: FrameReviewer.SceneReview?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(index)")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .frame(width: 18, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                Text(headline.isEmpty ? name : headline).lineLimit(2)
                HStack(spacing: 6) {
                    Text(name)
                    if isNarrating {
                        ProgressView().controlSize(.mini)
                    } else if let n = scene.narration, narrationCurrent {
                        Label(String(format: "%.1f s", n.duration), systemImage: "waveform").labelStyle(.titleAndIcon)
                    } else if !narrationCurrent {
                        Label(scene.narration == nil ? "Not narrated" : "Narration out of date", systemImage: "waveform.slash")
                            .labelStyle(.titleAndIcon)
                    }
                    if scene.narration?.usedFallback == true {
                        Image(systemName: "arrow.triangle.branch").foregroundStyle(.orange)
                            .help("Narrated by a fallback engine")
                    }
                    if let review {
                        Image(systemName: review.ok ? "eye" : "eye.trianglebadge.exclamationmark")
                            .foregroundStyle(review.ok ? Color.secondary : Color.orange)
                            .help(review.ok ? "Vision review passed" : "Vision review found issues")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
    }
}

// MARK: - Preview

struct PreviewPane: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Theme.stageDark
                if let catalog = model.catalog, let i = model.selectedIndex {
                    let scene = model.project.scenes[i]
                    let format = model.project.format
                    TemplatePreview(entry: catalog.entry(scene.template), root: catalog.root,
                                    params: model.project.effectiveParams(for: scene, manifest: catalog.manifest(scene.template)),
                                    format: format, revision: model.previewRevision)
                        .aspectRatio(CGFloat(format.width) / CGFloat(format.height), contentMode: .fit)
                        .overlay { if model.showSafeArea { SafeAreaGuide(aspect: model.project.aspect) } }
                        .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
                        .padding(28)
                } else {
                    ContentUnavailableView("No scene selected", systemImage: "rectangle.on.rectangle",
                                           description: Text("Add a scene from the list on the left."))
                }
            }
            Divider()
            HStack {
                Button { model.previewRevision += 1 } label: { Label("Replay", systemImage: "arrow.counterclockwise") }
                Toggle("Safe area", isOn: $model.showSafeArea).toggleStyle(.checkbox)
                Spacer()
                Text("\(model.project.format.width) × \(model.project.format.height) · \(model.project.fps) fps")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
    }
}

/// Dashed lines where platform UI covers the frame.
struct SafeAreaGuide: View {
    let aspect: AspectPreset
    var body: some View {
        GeometryReader { geo in
            let (top, bottom) = aspect.safeArea
            Path { p in
                p.move(to: CGPoint(x: 0, y: geo.size.height * top))
                p.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height * top))
                p.move(to: CGPoint(x: 0, y: geo.size.height * (1 - bottom)))
                p.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height * (1 - bottom)))
            }
            .stroke(Color.accentColor.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [6, 5]))
        }
        .allowsHitTesting(false)
    }
}
