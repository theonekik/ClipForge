import ClipForgeCore
import SwiftUI

struct ContentView: View {
    @Bindable var model: AppModel

    var body: some View {
        NavigationSplitView {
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
        .navigationTitle(model.project.title)
        .navigationSubtitle(model.package?.url.deletingLastPathComponent().path(percentEncoded: false) ?? "")
        .toolbar { toolbar }
        .alert("ClipForge", isPresented: Binding(get: { model.errorMessage != nil },
                                                  set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("Format", selection: $model.project.aspect) {
                ForEach(AspectPreset.allCases) { Text($0.shortLabel).tag($0) }
            }
            .pickerStyle(.segmented)
            .help("Output format")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Picker("Voice", selection: $model.project.voice) {
                ForEach(model.voices, id: \.self) { Text($0.label).tag($0) }
            }
            .frame(minWidth: 190)
            .help("Narration voice for the whole project")

            Button {
                Task { await model.narrateAll() }
            } label: {
                Label(model.staleNarrationCount > 0 ? "Narrate (\(model.staleNarrationCount))" : "Narrated",
                      systemImage: "waveform")
            }
            .disabled(model.staleNarrationCount == 0 || !model.narrating.isEmpty)
            .help("Generate narration for scenes whose script or voice changed")

            if let p = model.exportProgress {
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
                         isNarrating: model.narrating.contains(scene.id))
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
                    ForEach(model.catalog?.manifests ?? []) { m in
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
                        Label("needs narration", systemImage: "exclamationmark.circle").foregroundStyle(.orange)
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
                Color(nsColor: .underPageBackgroundColor)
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
