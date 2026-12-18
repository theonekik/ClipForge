import AVFoundation
import ClipForgeCore
import SwiftUI

/// What ClipForge opens on: start a new video, or pick up one in progress.
struct HomeView: View {
    @Bindable var model: AppModel
    @State private var items: [LibraryView.Item] = []
    @State private var toTrash: LibraryView.Item?

    private var lastURL: URL? {
        UserDefaults.standard.string(forKey: AppModel.lastProjectKey).map { URL(fileURLWithPath: $0) }
    }

    var body: some View {
        let last = items.first { $0.url.standardizedFileURL == lastURL?.standardizedFileURL } ?? items.first
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                Text("ClipForge").font(.largeTitle.weight(.bold))
                HStack(alignment: .top, spacing: 18) {
                    Button { model.showNewVideo = true } label: {
                        VStack(spacing: 12) {
                            Image(systemName: "plus").font(.system(size: 40, weight: .light))
                            Text("New Video").font(.title3.weight(.semibold))
                            Text("From an idea or your script").font(.callout).foregroundStyle(.secondary)
                        }
                        .frame(width: 260, height: 200)
                        .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
                        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.tint.opacity(0.4), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut("n")

                    if let last {
                        Button { model.open(last.url) } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                ProjectPicture(url: last.picture).frame(width: 356, height: 200)
                                    .clipShape(RoundedRectangle(cornerRadius: 16))
                                    .overlay(alignment: .bottomLeading) {
                                        Label("Continue", systemImage: "play.fill")
                                            .font(.callout.weight(.semibold))
                                            .padding(.horizontal, 12).padding(.vertical, 7)
                                            .background(.regularMaterial, in: Capsule()).padding(12)
                                    }
                                Text(last.title).font(.headline).lineLimit(1)
                                Text("\(last.stage) · \(last.modified.formatted(.relative(presentation: .named)))")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            .frame(width: 356)
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.defaultAction)
                        .contextMenu {
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([last.url]) }
                            Divider()
                            Button("Move to Trash…", role: .destructive) { toTrash = last }
                        }
                    }
                }

                if items.count > 1 {
                    HStack {
                        Text("Your videos").font(.title2.weight(.semibold))
                        Spacer()
                        Button("Open Other…") { openOther() }
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 210, maximum: 260), spacing: 18, alignment: .top)], spacing: 22) {
                        ForEach(items.filter { $0.id != last?.id }) { item in
                            Button { model.open(item.url) } label: { ProjectCard(item: item) }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button("Open") { model.open(item.url) }
                                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                                    Divider()
                                    Button("Move to Trash…", role: .destructive) { toTrash = item }
                                }
                                .overlay(alignment: .topTrailing) { TrashButton { toTrash = item } }
                        }
                    }
                } else {
                    Button("Open Other…") { openOther() }
                }
            }
            .padding(36)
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

    private func openOther() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init(filenameExtension: "clipforge")!]
        panel.treatsFilePackagesAsDirectories = false
        if panel.runModal() == .OK, let url = panel.url { model.open(url) }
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
