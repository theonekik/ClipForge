import ClipForgeCore
import SwiftUI

/// Choose how a faceless video looks: your looks as picture cards, and the
/// Studio library of styles to make a new look from with Claude Code.
struct LooksSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var tab = 0
    @State private var search = ""
    @State private var category = "All"
    @State private var styles: [Studio.Style] = []
    @State private var picked: Studio.Style?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $tab) {
                    Text("Your Looks").tag(0)
                    Text("Studio").tag(1)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                if tab == 1 {
                    Picker("Category", selection: $category) {
                        Text("All").tag("All")
                        ForEach(categories, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                    TextField("Search styles", text: $search).textFieldStyle(.roundedBorder).frame(width: 200)
                }
            }
            .padding(14)
            Divider()
            if tab == 0 { yourLooks } else { studio }
            Divider()
            HStack {
                if tab == 1 {
                    Text(Studio.claudePath == nil ? "Studio needs Claude Code on this Mac." :
                            "Claude Code builds the look on your Mac (20–60 min, uses your Claude plan). It shows in Activity.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                if tab == 1 {
                    Button("Make Look") {
                        if let picked { model.makeStudioLook(picked, useIt: true); dismiss() }
                    }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(picked == nil || Studio.claudePath == nil || model.project.faceless?.voiceTrack == nil)
                }
            }
            .padding(14)
        }
        .frame(width: 860, height: 620)
        .task { styles = Studio.styles() }
    }

    private var categories: [String] { Array(Set(styles.map(\.category))).sorted() }

    private var filtered: [Studio.Style] {
        styles.filter { s in
            (category == "All" || s.category == category)
                && (search.isEmpty || s.name.localizedCaseInsensitiveContains(search) || s.summary.localizedCaseInsensitiveContains(search))
        }
    }

    private let columns = [GridItem(.adaptive(minimum: 190, maximum: 240), spacing: 14)]

    private var yourLooks: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach((model.looks?.looks ?? []).filter { $0.kind == .film }) { look in
                    let on = model.project.faceless?.look == look.id
                    Button {
                        if !on { model.useLook(look.id) }; dismiss()
                    } label: {
                        LookCard(name: look.name, detail: on ? "In this video" : look.mode == .studio ? "Made in Studio" : look.summary,
                                 poster: model.looks?.poster(look.id), selected: on)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
        }
    }

    @ViewBuilder private var studio: some View {
        if styles.isEmpty {
            ContentUnavailableView {
                Label("Studio styles aren't downloaded yet", systemImage: "paintpalette")
            } description: {
                Text("About 150 MB of styles from Lemo-Opuscar, Muse and the shorts skills.")
            } actions: {
                Button("Download Styles") {
                    let job = model.activity.run("Download Studio styles") { job in
                        try await Studio.setUp { s in await MainActor.run { job.detail = s } }
                    }
                    Task { while job.state == .running { try? await Task.sleep(for: .seconds(1)) }; styles = Studio.styles() }
                }
            }
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(filtered) { s in
                        Button { picked = s } label: {
                            LookCard(name: s.name, detail: s.category, poster: s.poster, selected: picked?.id == s.id,
                                     symbol: symbol(s))
                        }
                        .buttonStyle(.plain)
                        .help(s.summary)
                    }
                }
                .padding(16)
            }
        }
    }

    private func symbol(_ s: Studio.Style) -> String {
        let id = s.id.lowercased()
        if id.contains("minecraft") { return "cube.fill" }
        if id.contains("roblox") { return "gamecontroller.fill" }
        if id.contains("film") { return "film" }
        if id.contains("cooking") { return "frying.pan" }
        if id.contains("asmr") { return "ear" }
        if id.contains("stick") { return "figure.walk" }
        return "paintpalette"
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
