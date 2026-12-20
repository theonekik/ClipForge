import ClipForgeCore
import SwiftUI
import UniformTypeIdentifiers

/// What a look picker hands back: a look that's ready, or a Studio style that
/// Claude Code turns into a look first.
enum LookChoice: Equatable {
    case ready(String)
    case studio(Studio.Style)
}

/// Every look and style in one gallery: the ready looks first, then all the
/// Studio styles from the skill libraries, filterable by category and search.
struct LookGallery: View {
    @Bindable var model: AppModel
    @Binding var choice: LookChoice?
    /// A full page: bigger cards, more room.
    var wide = false
    @State private var search = ""
    @State private var category = "All"
    @State private var styles: [Studio.Style] = Studio.styles()
    @State private var downloading = false
    @State private var importing = false
    @State private var importResult: String?
    @State private var toRemove: LookChoice?
    @State private var hiddenCount = StyleLibrary.hidden().count

    private var columns: [GridItem] {
        wide ? [GridItem(.adaptive(minimum: 230, maximum: 320), spacing: 20)]
             : [GridItem(.adaptive(minimum: 172, maximum: 230), spacing: 14)]
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search \(readyLooks.count + styles.count) looks and styles", text: $search).textFieldStyle(.plain)
                Menu {
                    Button("Import Style Skill…", systemImage: "square.and.arrow.down") { importing = true }
                    let missing = styles.filter { $0.poster == nil }.count
                    if missing > 0 {
                        Button("Make \(missing) Missing Preview\(missing == 1 ? "" : "s")", systemImage: "photo.badge.plus") {
                            let settings = model.settings
                            model.activity.run("Style previews") { job in
                                _ = await StylePosters.makeMissing(settings: settings) { s in await MainActor.run { job.detail = s } }
                            }
                        }
                    }
                    if hiddenCount > 0 {
                        Button("Show \(hiddenCount) Removed Style\(hiddenCount == 1 ? "" : "s") Again", systemImage: "eye") {
                            try? StyleLibrary.restoreHidden(); reload()
                        }
                    }
                } label: {
                    Label("Import", systemImage: "plus").labelStyle(.titleAndIcon).font(.system(size: 12, weight: .medium))
                }
                .menuStyle(.borderlessButton).fixedSize()
                .help("Add a style skill (a .zip or folder with a SKILL.md) to the gallery")
            }
            .padding(.horizontal, 12).frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.panelFill))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.border))
            .padding(.horizontal, 16).padding(.top, 14)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(["All", "Ready"] + categories, id: \.self) { c in
                        Button { category = c } label: {
                            Text(c).font(.system(size: 12, weight: category == c ? .semibold : .regular))
                                .foregroundStyle(category == c ? .white : .primary)
                                .padding(.horizontal, 14).frame(height: 30)
                                .background(Capsule().fill(category == c ? AnyShapeStyle(Theme.orangeFill) : AnyShapeStyle(Theme.panelFill)))
                                .overlay(Capsule().strokeBorder(category == c ? .clear : Theme.border))
                        }
                        .buttonStyle(.card)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if category == "All" || category == "Ready", !shownReady.isEmpty {
                        SectionHeader(title: "Popular Styles", detail: "Ready now: makes a video in minutes")
                        LazyVGrid(columns: columns, spacing: 16) {
                            ForEach(shownReady) { look in
                                Button { choice = .ready(look.id) } label: {
                                    LookCard(name: look.name, detail: look.mode == .studio ? "Made in Studio" : look.category,
                                             poster: model.looks?.poster(look.id), selected: choice == .ready(look.id),
                                             shapes: ["16:9", "9:16"])
                                }
                                .buttonStyle(.plain).help(look.summary)
                                .contextMenu {
                                    Button("New Video in This Style") { model.startVideo(in: .ready(look.id)) }
                                    if look.mode == .studio {
                                        Button("Delete Look…", role: .destructive) { toRemove = .ready(look.id) }
                                    }
                                }
                            }
                        }
                    }
                    if category != "Ready" {
                        SectionHeader(title: "Studio styles", detail: "Prepared styles run locally; other styles need a coding model.")
                            .padding(.top, 10)
                        if !Studio.isSetUp {
                            HStack {
                                Text("\(Studio.repos.count) style libraries, about 150 MB.").foregroundStyle(.secondary)
                                Button(downloading ? "Downloading…" : "Download Styles") { download() }.disabled(downloading)
                            }
                            .font(.system(size: 12))
                        }
                        LazyVGrid(columns: columns, spacing: 16) {
                            ForEach(shownStyles) { s in
                                Button { choice = .studio(s) } label: {
                                    LookCard(name: s.name, detail: s.isPrepared ? "Local preparation" : s.category, poster: s.poster,
                                             selected: choice == .studio(s), symbol: Self.symbol(s), shapes: s.madeFor)
                                }
                                .buttonStyle(.plain).help(s.summary)
                                .contextMenu {
                                    Button("New Video in This Style") { model.startVideo(in: .studio(s)) }
                                    Divider()
                                    Button("Remove from Gallery…", role: .destructive) { toRemove = .studio(s) }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 16)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.zip, .folder], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            var lines: [String] = []
            for url in urls {
                let ok = url.startAccessingSecurityScopedResource()
                defer { if ok { url.stopAccessingSecurityScopedResource() } }
                do { lines.append(try StyleLibrary.importStyles(from: url).description) }
                catch { lines.append("\(url.lastPathComponent): \(error.localizedDescription)") }
            }
            reload(); category = "Imported"
            importResult = lines.joined(separator: "\n")
        }
        .alert("Import Style", isPresented: Binding(get: { importResult != nil }, set: { if !$0 { importResult = nil } })) {
            Button("OK") { importResult = nil }
        } message: { Text(importResult ?? "") }
        .confirmationDialog(removeTitle, isPresented: Binding(get: { toRemove != nil }, set: { if !$0 { toRemove = nil } })) {
            Button(removeButton, role: .destructive) { remove() }
        } message: {
            Text(removeMessage)
        }
    }

    private var removeTitle: String {
        switch toRemove {
        case .ready(let id): "Delete the look “\(model.looks?.look(id)?.name ?? id)”?"
        case .studio(let s): "Remove “\(s.name)” from the gallery?"
        case nil: ""
        }
    }
    private var removeButton: String { if case .ready = toRemove { "Move to Trash" } else { "Remove" } }
    private var removeMessage: String {
        switch toRemove {
        case .ready: "Videos already made with it keep their exports. It goes to the Trash, so you can get it back."
        case .studio(let s) where s.id.hasPrefix("imported/"): "The imported skill goes to the Trash. You can import it again any time."
        case .studio: "It's hidden from the gallery. Bring it back with Import → Show Removed Styles Again."
        case nil: ""
        }
    }

    private func remove() {
        switch toRemove {
        case .ready(let id):
            try? FileManager.default.trashItem(at: LookCatalog.userRoot.appendingPathComponent(id), resultingItemURL: nil)
            if let root = LookCatalog.locateRoot() { model.looks = LookCatalog(root: root) }
            if choice == .ready(id) { choice = nil }
        case .studio(let s):
            do { try StyleLibrary.remove(s) } catch { model.errorMessage = "Couldn't remove \(s.name): \(error.localizedDescription)" }
            if choice == .studio(s) { choice = nil }
        case nil: break
        }
        toRemove = nil
        reload()
    }

    private func reload() { styles = Studio.styles(); hiddenCount = StyleLibrary.hidden().count }

    private var readyLooks: [Look] { model.looks?.looks ?? [] }
    private var categories: [String] { Array(Set(styles.filter { $0.poster != nil }.map(\.category))).sorted() }

    private var shownReady: [Look] {
        // Only styles with a preview picture are shown (Kiran, 2026-12-18).
        readyLooks.filter { model.looks?.poster($0.id) != nil }.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.summary.localizedCaseInsensitiveContains(search) }
    }

    private var shownStyles: [Studio.Style] {
        styles.filter { s in
            s.poster != nil && (category == "All" || s.category == category)
                && (search.isEmpty || s.name.localizedCaseInsensitiveContains(search) || s.summary.localizedCaseInsensitiveContains(search)
                    || s.category.localizedCaseInsensitiveContains(search))
        }
    }

    private func download() {
        downloading = true
        let job = model.activity.run("Download Studio styles") { job in
            try await Studio.setUp { s in await MainActor.run { job.detail = s } }
        }
        Task {
            while job.state == .running { try? await Task.sleep(for: .seconds(1)) }
            styles = Studio.styles(); downloading = false
        }
    }

    static func symbol(_ s: Studio.Style) -> String {
        let id = s.id.lowercased()
        if id.contains("minecraft") { return "cube.fill" }
        if id.contains("roblox") { return "gamecontroller.fill" }
        if id.contains("film") { return "film" }
        if id.contains("cooking") { return "frying.pan" }
        if id.contains("asmr") { return "ear" }
        if id.contains("stick") { return "figure.walk" }
        if id.contains("pencil") { return "pencil.and.scribble" }
        if id.contains("storybook") { return "book" }
        if id.contains("motion") { return "circle.hexagongrid" }
        if id.contains("tilt") { return "building.2" }
        if id.contains("cartoon") { return "theatermasks" }
        return "paintpalette"
    }
}

private struct SectionHeader: View {
    let title: String
    let detail: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 14, weight: .semibold))
            Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}

/// The toolbar's Look sheet: change this video's look, or build a new one.
struct LooksSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var choice: LookChoice?

    var body: some View {
        VStack(spacing: 0) {
            LookGallery(model: model, choice: $choice)
            Divider()
            HStack {
                if case .studio(let s) = choice, !Studio.canPrepare(s) {
                    Text("Building a style needs Claude Code, Antigravity, Codex or a model in Settings.").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(action: apply) { Text(buttonTitle) }
                    .buttonStyle(.primary).keyboardShortcut(.defaultAction)
                    .disabled(!canApply)
            }
            .padding(14)
        }
        .frame(width: 900, height: 660)
        .onAppear { if let id = model.project.faceless?.look { choice = .ready(id) } }
    }

    private var buttonTitle: String {
        switch choice {
        case .studio: "Build This Look"
        default: "Use Look"
        }
    }

    private var canApply: Bool {
        switch choice {
        case .ready(let id): id != model.project.faceless?.look
        case .studio(let s): Studio.canPrepare(s) && model.project.faceless?.voiceTrack != nil
        case nil: false
        }
    }

    private func apply() {
        switch choice {
        case .ready(let id): model.useLook(id)
        case .studio(let s): model.makeStudioLook(s, useIt: true)
        case nil: break
        }
        dismiss()
    }
}

/// The look row in the New Video form: the chosen look's card and a button
/// that opens the whole gallery.
struct LookField: View {
    @Bindable var model: AppModel
    @Binding var choice: LookChoice?
    @State private var showGallery = false

    var body: some View {
        HStack(spacing: 14) {
            switch choice {
            case .studio(let s):
                LookCard(name: s.name, detail: s.isPrepared ? "Local preparation" : "Studio · built first, then used", poster: s.poster, selected: false,
                         symbol: LookGallery.symbol(s)).frame(width: 150)
            case .ready(let id):
                LookCard(name: model.looks?.look(id)?.name ?? id, detail: model.looks?.look(id)?.category ?? "",
                         poster: model.looks?.poster(id), selected: false).frame(width: 150)
            case nil:
                EmptyView()
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Browse All \((model.looks?.looks.count ?? 0) + Studio.styles().count) Looks…") { showGallery = true }
            }
        }
        .sheet(isPresented: $showGallery) {
            VStack(spacing: 0) {
                LookGallery(model: model, choice: $choice)
                Divider()
                HStack { Spacer(); Button("Done") { showGallery = false }.keyboardShortcut(.defaultAction) }.padding(14)
            }
            .frame(width: 900, height: 660)
        }
    }

    private var summary: String {
        switch choice {
        case .studio(let s): s.isPrepared ? "ClipForge prepares and checks \(s.name) locally without a coding model." : "\(StudioBuilder.firstName) builds \(s.name) on your Mac first (20–60 min). The video uses it as soon as it's ready."
        case .ready(let id): model.looks?.look(id)?.summary ?? ""
        case nil: ""
        }
    }
}

struct LookCard: View {
    let name: String
    let detail: String
    let poster: URL?
    let selected: Bool
    var symbol = "paintpalette"
    /// Shape badges over the picture ("16:9", "9:16").
    var shapes: [String] = []
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Rectangle().fill(Color.secondary.opacity(0.12))
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay { PosterImage(url: poster, symbol: symbol) }
                .overlay(alignment: .bottomLeading) {
                    if !shapes.isEmpty {
                        HStack(spacing: 4) {
                            ForEach(shapes, id: \.self) { s in
                                HStack(spacing: 3) {
                                    RoundedRectangle(cornerRadius: 1.5).strokeBorder(.white, lineWidth: 1.2)
                                        .frame(width: s == "9:16" ? 6 : 10, height: s == "9:16" ? 10 : 6)
                                    Text(s).font(.system(size: 9, weight: .semibold).monospacedDigit()).fixedSize()
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5).padding(.vertical, 3)
                                .background(Capsule().fill(.black.opacity(0.55)))
                            }
                        }
                        .padding(6)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? Color.accentColor : Color.primary.opacity(hover ? 0.25 : 0.06),
                                                                          lineWidth: selected ? 3 : 1))
                .shadow(color: .black.opacity(hover ? 0.18 : 0.05), radius: hover ? 12 : 3, y: hover ? 6 : 2)
                .scaleEffect(hover ? 1.02 : 1)
                .animation(.spring(duration: 0.25, bounce: 0.2), value: hover)
            Text(name).font(.system(size: 12, weight: .medium)).lineLimit(1)
            Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }
}
