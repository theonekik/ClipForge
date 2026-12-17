import ClipForgeCore
import SwiftUI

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
    @State private var search = ""
    @State private var category = "All"
    @State private var styles: [Studio.Style] = Studio.styles()
    @State private var downloading = false

    private let columns = [GridItem(.adaptive(minimum: 172, maximum: 230), spacing: 14)]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search \(readyLooks.count + styles.count) looks and styles", text: $search).textFieldStyle(.plain)
            }
            .padding(.horizontal, 12).frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1)))
            .padding(.horizontal, 16).padding(.top, 14)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(["All", "Ready"] + categories, id: \.self) { c in
                        Button { category = c } label: {
                            Text(c).font(.system(size: 12, weight: category == c ? .semibold : .regular))
                                .padding(.horizontal, 10).frame(height: 24)
                                .background(Capsule().fill(category == c ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if category == "All" || category == "Ready", !shownReady.isEmpty {
                        SectionHeader(title: "Ready now", detail: "Makes a video in minutes")
                        LazyVGrid(columns: columns, spacing: 16) {
                            ForEach(shownReady) { look in
                                Button { choice = .ready(look.id) } label: {
                                    LookCard(name: look.name, detail: look.mode == .studio ? "Made in Studio" : look.category,
                                             poster: model.looks?.poster(look.id), selected: choice == .ready(look.id))
                                }
                                .buttonStyle(.plain).help(look.summary)
                            }
                        }
                    }
                    if category != "Ready" {
                        SectionHeader(title: "Studio styles", detail: "Claude Code builds the look once on your Mac (20–60 min), then it's ready for every video")
                            .padding(.top, 10)
                        if styles.isEmpty {
                            HStack {
                                Text("\(Studio.repos.count) style libraries, about 150 MB.").foregroundStyle(.secondary)
                                Button(downloading ? "Downloading…" : "Download Styles") { download() }.disabled(downloading)
                            }
                            .font(.system(size: 12))
                        }
                        LazyVGrid(columns: columns, spacing: 16) {
                            ForEach(shownStyles) { s in
                                Button { choice = .studio(s) } label: {
                                    LookCard(name: s.name, detail: s.category, poster: s.poster,
                                             selected: choice == .studio(s), symbol: Self.symbol(s))
                                }
                                .buttonStyle(.plain).help(s.summary)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 16)
            }
        }
    }

    private var readyLooks: [Look] { model.looks?.looks ?? [] }
    private var categories: [String] { Array(Set(styles.map(\.category))).sorted() }

    private var shownReady: [Look] {
        readyLooks.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.summary.localizedCaseInsensitiveContains(search) }
    }

    private var shownStyles: [Studio.Style] {
        styles.filter { s in
            (category == "All" || s.category == category)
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
                if case .studio = choice, Studio.claudePath == nil {
                    Text("Studio needs Claude Code on this Mac.").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(action: apply) { Text(buttonTitle) }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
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
        case .studio: Studio.claudePath != nil && model.project.faceless?.voiceTrack != nil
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
                LookCard(name: s.name, detail: "Studio · built first, then used", poster: s.poster, selected: false,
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
        case .studio(let s): "Claude Code builds \(s.name) on your Mac first (20–60 min). The video uses it as soon as it's ready."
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

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Rectangle().fill(Color.secondary.opacity(0.12))
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    if let poster, let image = NSImage(contentsOf: poster) {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Image(systemName: symbol).font(.system(size: 28)).foregroundStyle(.tertiary)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: selected ? 3 : 0))
            Text(name).font(.system(size: 12, weight: .medium)).lineLimit(1)
            Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        }
        .contentShape(Rectangle())
    }
}
