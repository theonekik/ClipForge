import AVFoundation
import ClipForgeCore
import SwiftUI

/// What ClipForge Studio opens on (the owner's reference design): header, the kinds
/// of video to start, Quick Start styles and recent projects. With `allProjects`
/// it is the Projects page: every video as a list.
struct HomeView: View {
    @Bindable var model: AppModel
    var allProjects = false
    @State private var items: [LibraryView.Item] = []
    @State private var toTrash: LibraryView.Item?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                if allProjects {
                    Text("Projects").font(.system(size: 28, weight: .bold))
                } else {
                    header
                    section("Start a New Video") { starters }
                    quickStart
                }
                recent
            }
            .padding(.horizontal, 36).padding(.vertical, 30)
            .frame(maxWidth: 1240, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { items = LibraryView.load(model) }
        .confirmationDialog("Move “\(toTrash?.title ?? "")” to the Trash?", isPresented: Binding(
            get: { toTrash != nil }, set: { if !$0 { toTrash = nil } })) {
            Button("Move to Trash", role: .destructive) {
                if let item = toTrash { model.trash(item.url) }
                toTrash = nil
                items = LibraryView.load(model)
            }
        } message: {
            Text("Its script, voice, pictures and exports go with it. You can put it back from the Trash in Finder.")
        }
        .onChange(of: model.showNewVideo) { items = LibraryView.load(model) }
    }

    private var header: some View {
        HStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 84, height: 84)
                .shadow(color: Theme.magenta.opacity(0.35), radius: 14, y: 4)
            VStack(alignment: .leading, spacing: 4) {
                (Text("ClipForge ").foregroundStyle(.primary) + Text("Studio").foregroundStyle(Theme.amber))
                    .font(.system(size: 40, weight: .bold))
                Text("Create explainer, talking head and animated videos — fast and easy.")
                    .font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.lavender)
            }
        }
    }

    private func section<C: View>(_ title: String, trailing: AnyView? = nil, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(title).font(.system(size: 22, weight: .bold))
                Spacer()
                if let trailing { trailing }
            }
            content()
        }
    }

    // MARK: Start a New Video

    private struct Starter: Identifiable {
        let id: String, title: String, text: String, icon: String
    }

    private var starterList: [Starter] {
        var list = [Starter(id: "faceless", title: "Explainer Video", text: "Turn an idea into a polished explainer", icon: "play.rectangle.fill")]
        let skills: [(String, String, String, String)] = [
            ("talking-head", "Talking Head", "Use your own video with graphics & captions", "person"),
            ("diagram", "Diagram Animation", "Explain ideas with visual diagrams", "rectangle.connected.to.line.below"),
            ("whiteboard", "Whiteboard", "Hand-drawn style explainers", "pencil.and.scribble"),
            ("data-story", "Data Story", "Turn data into a story with visuals", "chart.bar.fill"),
        ]
        for (id, title, text, icon) in skills where model.skills.skill(id) != nil {
            list.append(Starter(id: id, title: title, text: text, icon: icon))
        }
        return list
    }

    private var starters: some View {
        HStack(spacing: 14) {
            ForEach(Array(starterList.enumerated()), id: \.element.id) { i, s in
                Button {
                    if s.id == "faceless" { model.startVideo(in: .ready(model.channel.look)) }
                    else { model.startVideo(skill: s.id) }
                } label: {
                    VStack(spacing: 10) {
                        Image(systemName: s.icon).font(.system(size: 30, weight: .regular))
                            .foregroundStyle(i == 0 ? AnyShapeStyle(Theme.amber) : AnyShapeStyle(Theme.lavender))
                            .frame(height: 40)
                        Text(s.title).font(.system(size: 15, weight: .bold)).foregroundStyle(.primary)
                        Text(s.text).font(.system(size: 12)).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 22)
                    .frame(maxWidth: .infinity, minHeight: 170)
                    .panel(radius: 14, highlighted: i == 0)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.card)
                .keyboardShortcut(i == 0 ? KeyboardShortcut("n") : nil)
            }
        }
    }

    // MARK: Quick Start (real style previews)

    private struct Quick: Identifiable { let id: String; let name: String; let poster: URL; let minutes: Double }

    private var quickList: [Quick] {
        guard let looks = model.looks else { return [] }
        let lengths = [1.0, 0.75, 2, 1]
        let ordered = looks.looks.sorted { ($0.id == model.channel.look ? 0 : 1) < ($1.id == model.channel.look ? 0 : 1) }
        return ordered.compactMap { l in looks.poster(l.id).map { (l, $0) } }.prefix(4).enumerated()
            .map { i, p in Quick(id: p.0.id, name: p.0.name, poster: p.1, minutes: lengths[i % lengths.count]) }
    }

    @ViewBuilder private var quickStart: some View {
        let list = quickList
        if !list.isEmpty {
            section("Quick Start", trailing: AnyView(
                Button { model.page = .styles } label: {
                    HStack(spacing: 6) { Text("View All Styles"); Image(systemName: "arrow.right") }
                        .font(.system(size: 13, weight: .semibold))
                }.buttonStyle(.plain).foregroundStyle(.primary.opacity(0.85)))) {
                HStack(spacing: 14) {
                    ForEach(list) { q in
                        Button { model.startVideo(in: .ready(q.id), minutes: q.minutes) } label: {
                            Color.clear.aspectRatio(16 / 9, contentMode: .fit)
                                .overlay { ProjectPicture(url: q.poster) }
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                .overlay(alignment: .bottomTrailing) {
                                    Text(clock(q.minutes * 60)).font(.caption.monospacedDigit().weight(.semibold))
                                        .padding(.horizontal, 7).padding(.vertical, 3)
                                        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 6))
                                        .foregroundStyle(.white).padding(8)
                                }
                                .overlay(alignment: .bottomLeading) {
                                    Text(q.name).font(.caption.weight(.semibold)).foregroundStyle(.white)
                                        .padding(.horizontal, 7).padding(.vertical, 3)
                                        .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 6)).padding(8)
                                }
                                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.lavender.opacity(0.18)))
                        }
                        .buttonStyle(.card)
                        .help("New \(clock(q.minutes * 60)) video in \(q.name)")
                    }
                }
            }
        }
    }

    // MARK: Recent Projects

    @ViewBuilder private var recent: some View {
        let shown = allProjects ? items : Array(items.prefix(5))
        section(allProjects ? "All videos" : "Recent Projects", trailing: AnyView(
            Button("Open Project…") { openOther() }.buttonStyle(.soft))) {
            if shown.isEmpty {
                Text("Your videos show up here.").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 70).panel()
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { i, item in
                        if i > 0 { Divider().opacity(0.5) }
                        ProjectRow(item: item, open: { model.open(item.url) }, trash: { toTrash = item })
                    }
                }
                .panel(radius: 12)
            }
        }
    }

    private func openOther() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init(filenameExtension: "clipforge")!]
        panel.treatsFilePackagesAsDirectories = false
        if panel.runModal() == .OK, let url = panel.url { model.open(url) }
    }
}

/// One video in the Recent Projects list: picture, title, kind · shape, when, state, menu.
struct ProjectRow: View {
    let item: LibraryView.Item
    let open: () -> Void
    let trash: () -> Void
    @State private var hover = false

    private var rendered: Bool {
        let exports = item.url.appendingPathComponent("exports")
        return !((try? FileManager.default.contentsOfDirectory(atPath: exports.path)) ?? []).filter { $0.hasSuffix(".mp4") }.isEmpty
    }

    var body: some View {
        HStack(spacing: 16) {
            ProjectPicture(url: item.picture).frame(width: 96, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Text([item.kind, item.formats].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(item.modified.formatted(.relative(presentation: .named)))
                .font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 130, alignment: .leading)
            let done = rendered
            Text(done ? "Rendered" : "Draft").font(.system(size: 12, weight: .semibold))
                .foregroundStyle(done ? Theme.ok : .secondary)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6).fill(done ? Theme.ok.opacity(0.16) : Color.primary.opacity(0.08)))
                .frame(width: 90)
            Menu {
                Button("Open") { open() }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                Divider()
                Button("Move to Trash…", role: .destructive) { trash() }
            } label: { Image(systemName: "ellipsis").font(.system(size: 15, weight: .bold)) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).frame(width: 30)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Color.primary.opacity(hover ? 0.05 : 0))
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .onHover { hover = $0 }
    }
}

struct ProjectCard: View {
    let item: LibraryView.Item
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear.aspectRatio(16 / 9, contentMode: .fit)
                .overlay { ProjectPicture(url: item.picture) }
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(alignment: .bottomTrailing) {
                    if item.length > 0 {
                        Text(clock(item.length)).font(.caption.monospacedDigit().weight(.medium))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 5))
                            .foregroundStyle(.white).padding(8)
                    }
                }
            Text(item.title).font(.callout.weight(.medium)).lineLimit(2)
            Text("\(item.stage) · \(item.modified.formatted(.relative(presentation: .named)))")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

/// A frame from a video, or an image, filling its frame.
struct ProjectPicture: View {
    let url: URL?
    @State private var image: NSImage?

    var body: some View {
        Rectangle().fill(Color(white: 0.16))
            .overlay {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: "film").font(.largeTitle).foregroundStyle(.secondary)
                }
            }
            .clipped()
            .task(id: url) { image = await Self.load(url) }
    }

    static func load(_ url: URL?) async -> NSImage? {
        guard let url else { return nil }
        if ["png", "jpg", "jpeg"].contains(url.pathExtension.lowercased()) { return await Thumbnails.load(url) }
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 640, height: 640)
        let d = (try? await asset.load(.duration).seconds) ?? 0
        guard let cg = try? await gen.image(at: CMTime(seconds: min(8, d * 0.2), preferredTimescale: 600)).image else { return nil }
        return NSImage(cgImage: cg, size: .zero)
    }
}

/// A small trash button that shows on a card while the pointer is over it.
struct TrashButton: View {
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: "trash").font(.callout.weight(.semibold))
                .padding(7).background(.regularMaterial, in: Circle())
        }
        .buttonStyle(.plain)
        .help("Move to Trash")
        .padding(8)
        .opacity(hover ? 1 : 0)
        .onHover { hover = $0 }
        .frame(width: 60, height: 60, alignment: .topTrailing)
        .contentShape(Rectangle())
    }
}
