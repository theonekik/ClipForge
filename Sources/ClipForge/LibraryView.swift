import ClipForgeCore
import SwiftUI

/// Every video in ~/Movies/ClipForge and recent projects, with where each one is.
struct LibraryView: View {
    @Bindable var model: AppModel
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var items: [Item] = []
    @State private var query = ""
    @State private var selection: Item.ID?

    struct Item: Identifiable, Hashable {
        var id: URL { url }
        let url: URL
        let title: String
        let kind: String
        let look: String
        let stage: String
        let formats: String
        let length: Double
        let modified: Date
        /// A movie or image to take the card's picture from.
        var picture: URL? = nil
    }

    var body: some View {
        let shown = query.isEmpty ? items : items.filter { $0.title.localizedCaseInsensitiveContains(query) }
        Table(shown, selection: $selection) {
            TableColumn("Title") { i in Text(i.title).fontWeight(i.url == model.package?.url ? .semibold : .regular) }
                .width(min: 200, ideal: 320)
            TableColumn("Type", value: \.kind).width(min: 80, ideal: 110)
            TableColumn("Look", value: \.look).width(min: 80, ideal: 120)
            TableColumn("Stage", value: \.stage).width(min: 80, ideal: 110)
            TableColumn("Shapes", value: \.formats).width(min: 60, ideal: 90)
            TableColumn("Length") { i in Text(i.length > 0 ? clock(i.length) : "–").monospacedDigit() }.width(60)
            TableColumn("Changed") { i in Text(i.modified.formatted(.relative(presentation: .named))) }.width(min: 90, ideal: 120)
        }
        .contextMenu(forSelectionType: Item.ID.self) { ids in
            if let id = ids.first {
                Button("Open") { open(id) }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([id]) }
                Divider()
                Button("Move to Trash", role: .destructive) { model.trash(id); reload() }
            }
        } primaryAction: { ids in if let id = ids.first { open(id) } }
        .searchable(text: $query, prompt: "Find a video")
        .overlay { if items.isEmpty { ContentUnavailableView("No videos yet", systemImage: "film.stack") } }
        .toolbar {
            Button { model.showNewVideo = true; dismissWindow(id: "library") } label: { Label("New Video", systemImage: "plus") }
            Button { reload() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
        }
        .navigationTitle("Library")
        .task { reload() }
    }

    private func open(_ url: URL) {
        model.open(url)
        dismissWindow(id: "library")
    }

    private func reload() { items = Self.load(model) }

    /// Every video: the projects folder, recent documents and the open one, newest first.
    static func picture(_ project: Project, url: URL, looks: LookCatalog?) -> URL? {
        let pkg = ProjectPackage(url: url)
        let exports = ((try? FileManager.default.contentsOfDirectory(at: pkg.exports, includingPropertiesForKeys: nil)) ?? [])
            .filter { ["mp4", "mov"].contains($0.pathExtension.lowercased()) && !$0.lastPathComponent.contains(".partial") }
            .sorted { a, b in a.lastPathComponent.contains("16x9") && !b.lastPathComponent.contains("16x9") }
        if let e = exports.first { return e }
        if let f = project.footage { return pkg.media.appendingPathComponent(f.file) }
        if let look = project.faceless?.look { return looks?.poster(look) }
        return nil
    }

    static func load(_ model: AppModel) -> [Item] {
        let dir = AppModel.newProjectURL(title: "x").deletingLastPathComponent()
        var urls = Set((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "clipforge" } ?? [])
        for u in NSDocumentController.shared.recentDocumentURLs where u.pathExtension == "clipforge" { urls.insert(u) }
        if let u = model.package?.url { urls.insert(u) }
        let looks = model.looks
        return urls.compactMap { url in
            guard let project = try? ProjectPackage(url: url).load() else { return nil }
            let date = (try? FileManager.default.attributesOfItem(atPath: url.appendingPathComponent("project.json").path)[.modificationDate] as? Date)
                ?? .distantPast
            let plan = project.faceless
            let stage: String
            switch project.kind {
            case .faceless:
                let exported = FileManager.default.fileExists(atPath: FacelessExporter.exportURL(project, aspect: project.exportFormats.first ?? .landscape16x9, package: ProjectPackage(url: url)).path)
                stage = exported ? "Delivered" : plan?.voiceTrack == nil ? "Script" : plan?.voiceIsCurrent == false ? "Voice out of date" : plan?.shots.isEmpty == true ? "Voice" : "Pictures"
            case .talkingHead: stage = project.beats.isEmpty ? "Imported" : "Graphics"
            case .explainer: stage = "\(project.scenes.count) scenes"
            }
            return Item(url: url, title: project.title,
                        kind: project.kind == .faceless ? "Faceless" : project.kind == .talkingHead ? "Talking head" : "Explainer",
                        look: plan.flatMap { looks?.look($0.look)?.name } ?? project.skill ?? "",
                        stage: stage, formats: project.exportFormats.map(\.shortLabel).joined(separator: " "),
                        length: plan?.voiceTrack != nil ? plan!.duration : project.footage?.duration ?? 0, modified: date,
                        picture: Self.picture(project, url: url, looks: looks))
        }.sorted { $0.modified > $1.modified }
    }
}

struct LibraryButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button { openWindow(id: "library") } label: { Label("Library", systemImage: "square.grid.2x2") }
            .help("All your videos (⇧⌘L)")
    }
}

// MARK: - Activity

struct ActivityButton: View {
    let activity: Activity
    @State private var shown = false

    var body: some View {
        Button { shown.toggle() } label: {
            if let job = activity.running.first {
                HStack(spacing: 6) {
                    if let f = job.fraction { ProgressView(value: f).frame(width: 60) } else { ProgressView().controlSize(.small) }
                    Text(activity.running.count > 1 ? "\(activity.running.count) jobs" : job.title).font(.caption).lineLimit(1)
                        .frame(maxWidth: 160)
                }
            } else {
                Label("Activity", systemImage: "list.bullet.rectangle")
            }
        }
        .help("Background work: building, designing and exporting")
        .popover(isPresented: $shown, arrowEdge: .bottom) { ActivityList(activity: activity).frame(width: 380, height: 320) }
    }
}

struct ActivityList: View {
    let activity: Activity
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Activity").font(.headline)
                Spacer()
                Button("Clear Finished") { activity.clearFinished() }.disabled(activity.jobs.allSatisfy { $0.state == .running })
            }
            .padding(12)
            Divider()
            if activity.jobs.isEmpty {
                ContentUnavailableView("Nothing running", systemImage: "checkmark.circle",
                                       description: Text("Building, designing and exporting show up here."))
            } else {
                List(activity.jobs) { job in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            icon(job)
                            Text(job.title).fontWeight(.medium).lineLimit(1)
                            Spacer()
                            Text(elapsed(job)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            if job.state == .running {
                                Button("Cancel", systemImage: "xmark.circle.fill") { job.cancel() }.labelStyle(.iconOnly).buttonStyle(.borderless)
                            } else if let url = job.result {
                                Button("Show", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                            }
                        }
                        if job.state == .running, let f = job.fraction { ProgressView(value: f) }
                        Text(job.detail).font(.caption).foregroundStyle(job.state == .failed ? .red : .secondary).lineLimit(3)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 3)
                }
            }
        }
    }

    @ViewBuilder func icon(_ job: Activity.Job) -> some View {
        switch job.state {
        case .running: ProgressView().controlSize(.mini)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        case .cancelled: Image(systemName: "minus.circle").foregroundStyle(.secondary)
        }
    }

    func elapsed(_ job: Activity.Job) -> String {
        clock((job.finished ?? Date()).timeIntervalSince(job.started))
    }
}

// MARK: - Channel settings

struct ChannelSettings: View {
    @Bindable var model: AppModel

    private func bind<T>(_ kp: WritableKeyPath<ChannelPreset, T>) -> Binding<T> {
        Binding(get: { model.channel[keyPath: kp] },
                set: { var c = model.channel; c[keyPath: kp] = $0; model.settings.channel = c })
    }

    var body: some View {
        Form {
            Section {
                TextField("Channel name", text: bind(\.name))
                TextField("Audience", text: bind(\.audience), prompt: Text("e.g. curious adults who like money and history"))
            } footer: { Text("Every new faceless video starts with these. You can change any of them per video.") }
            Section("Voice") {
                LabeledContent("Voice") {
                    Text(model.channel.voice?.label(in: model.settings) ?? "The current project's voice")
                }
                Button("Use This Project's Voice") { var c = model.channel; c.voice = model.project.voice; model.settings.channel = c }
            }
            Section("Look and sound") {
                Picker("Look", selection: bind(\.look)) {
                    ForEach(model.looks?.looks ?? []) { Text($0.name).tag($0.id) }
                }
                Picker("Captions", selection: bind(\.captions)) {
                    ForEach(CaptionSettings.Style.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Picker("Music", selection: bind(\.music)) {
                    Text("The look's own").tag("look")
                    Text("None").tag("none")
                    ForEach(MusicBed.Mood.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0.rawValue) }
                }
            }
            Section("Length and shapes") {
                Stepper(value: bind(\.minutes), in: 1...20, step: 1) { Text("Long videos: about \(Int(model.channel.minutes)) minutes") }
                Toggle("16:9 for YouTube", isOn: shape(.landscape16x9))
                Toggle("9:16 for Shorts and Reels", isOn: shape(.portrait9x16))
            }
        }
        .formStyle(.grouped)
    }

    private func shape(_ a: AspectPreset) -> Binding<Bool> {
        Binding(get: { model.channel.formats.contains(a) },
                set: { on in
                    var c = model.channel
                    if on { if !c.formats.contains(a) { c.formats.append(a) } } else if c.formats.count > 1 { c.formats.removeAll { $0 == a } }
                    model.settings.channel = c
                })
    }
}
