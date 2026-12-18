import ClipForgeCore
import SwiftUI

/// The sidebar (ClipForge Studio look): where you are, the open video, background
/// work and whether the AI is ready, at a glance.
struct SideRail: View {
    @Bindable var model: AppModel
    @State private var showActivity = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            item("Home", "house", .home).keyboardShortcut("h", modifiers: [.command, .shift]).help("Home (⇧⌘H)")
            item("Projects", "folder", .projects).help("Every video you've made")
            item("Styles", "paintpalette", .styles).help("Every look and style")
            Button { model.showNewVideo = true } label: { RailLabel(title: "Templates", icon: "square.grid.2x2", selected: false) }
                .buttonStyle(.plain).help("Quick explainers and every kind of video")
            Divider().padding(.vertical, 8).padding(.horizontal, 8)
            Button { model.showNewVideo = true } label: { RailLabel(title: "Create", icon: "plus", selected: false) }
                .buttonStyle(.plain).help("Start a new video (⌘N)")
            // The video you have open, as a picture, so you can jump back to it.
            if model.package != nil {
                Divider().padding(.vertical, 8).padding(.horizontal, 8)
                Button { model.page = .video } label: { OpenVideoTile(model: model, selected: model.page == .video) }
                    .buttonStyle(.plain)
                    .help("Back to “\(model.project.title)”")
                    .transition(.scale.combined(with: .opacity))
            }
            Spacer()
            activity
            status
            SettingsLink { RailLabel(title: "Settings", icon: "gearshape", selected: false) }
                .buttonStyle(.plain)
        }
        .padding(.vertical, 16).padding(.horizontal, 12)
        .animation(Theme.quick, value: model.package != nil)
        .frame(width: 184)
        .background(scheme == .dark ? AnyShapeStyle(Theme.railDark.opacity(0.92)) : AnyShapeStyle(.background.secondary))
    }

    private func item(_ title: String, _ icon: String, _ page: AppModel.Page) -> some View {
        Button { model.page = page } label: { RailLabel(title: title, icon: icon, selected: model.page == page) }
            .buttonStyle(.plain)
    }

    /// "Ready · Local + Cloud": green when writing has a working model, amber when it needs setting up.
    private var status: some View {
        let writer = model.settings.model(for: .writing)
        let ready = writer?.isReady == true
        let local = writer.map { $0.agent != nil || $0.baseURL.contains("127.0.0.1") || $0.baseURL.contains("localhost") } ?? false
        return SettingsLink {
            HStack(spacing: 8) {
                Circle().fill(ready ? Theme.ok : Theme.amber).frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 1) {
                    Text(ready ? "Ready" : "Set up AI").font(.system(size: 12, weight: .semibold))
                    Text(ready ? (local ? "Local + Cloud" : "Cloud") : "Settings → Models").font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .panel(radius: 10)
        }
        .buttonStyle(.plain)
        .help(writer.map { "Writing with \($0.name)" } ?? "No writing model yet")
        .padding(.bottom, 4)
    }

    /// A ring with the running jobs' progress; click for the list.
    private var activity: some View {
        let running = model.activity.running
        let fraction = running.compactMap(\.fraction).min()
        return Button { showActivity.toggle() } label: {
            VStack(spacing: 4) {
                ZStack {
                    Circle().stroke(Color.secondary.opacity(0.2), lineWidth: 3)
                    if !running.isEmpty {
                        if let fraction {
                            Circle().trim(from: 0, to: fraction).stroke(Color.accentColor, style: .init(lineWidth: 3, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    } else {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 22, height: 22)
                Text(running.isEmpty ? "Idle" : fraction.map { "\(Int($0 * 100))%" } ?? "\(running.count) job\(running.count == 1 ? "" : "s")")
                    .font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(running.first.map { "\($0.title): \($0.detail)" } ?? "Background work")
        .popover(isPresented: $showActivity, arrowEdge: .trailing) {
            ActivityList(activity: model.activity).frame(width: 380, height: 320)
        }
    }
}

private struct RailLabel: View {
    let title: String
    let icon: String
    let selected: Bool
    @State private var hover = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 15, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Theme.amber : hover ? Color.primary : Color.secondary)
                .frame(width: 22)
            Text(title).font(.system(size: 13, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected || hover ? Color.primary : Color.primary.opacity(0.8))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).frame(height: 36)
        .background(RoundedRectangle(cornerRadius: 9).fill(selected
            ? AnyShapeStyle(LinearGradient(colors: [Theme.ember.opacity(0.42), Theme.ember.opacity(0.22)], startPoint: .leading, endPoint: .trailing))
            : AnyShapeStyle(Color.primary.opacity(hover ? 0.06 : 0))))
        .scaleEffect(hover && !selected ? 1.02 : 1)
        .animation(Theme.quick, value: hover)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }
}

/// Every look and style as a full page: browse, import, build and tidy up.
struct StylesPage: View {
    @Bindable var model: AppModel
    @State private var choice: LookChoice?

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Label { Text("Styles") } icon: { Image(systemName: "paintpalette.fill").foregroundStyle(Theme.lavender) }
                        .font(.system(size: 28, weight: .bold))
                    Text("Ready looks make a video in minutes. Studio styles are built once on your Mac, then ready for every video.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let choice {
                    HStack(spacing: 10) {
                        if model.package != nil, model.project.kind == .faceless {
                            Button(action: { apply(choice) }) { Label(applyTitle(choice), systemImage: "wand.and.stars") }
                                .buttonStyle(.soft)
                                .disabled(!canApply(choice))
                        }
                        Button { model.startVideo(in: choice) } label: {
                            Label("New Video in This Style", systemImage: "plus")
                        }
                        .buttonStyle(.primaryLarge)
                        .keyboardShortcut(.defaultAction)
                        .help("Pick the topic, length and voice; the video is made in this style")
                    }
                } else {
                    Text("Click a style to start a video in it").foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 28).padding(.top, 24).padding(.bottom, 4)
            LookGallery(model: model, choice: $choice, wide: true)
        }
        .onAppear { if let id = model.project.faceless?.look, model.package != nil, model.page == .styles { choice = .ready(id) } }
    }

    private func applyTitle(_ c: LookChoice) -> String {
        if case .studio = c { return "Build for “\(model.project.title)”" }
        return "Use in “\(model.project.title)”"
    }

    private func canApply(_ c: LookChoice) -> Bool {
        switch c {
        case .ready(let id): id != model.project.faceless?.look
        case .studio: StudioBuilder.available && model.project.faceless?.voiceTrack != nil
        }
    }

    private func apply(_ c: LookChoice) {
        switch c {
        case .ready(let id): model.useLook(id)
        case .studio(let s): model.makeStudioLook(s, useIt: true)
        }
        model.page = .video
    }
}

/// The open video in the rail: its first picture and a short title.
private struct OpenVideoTile: View {
    @Bindable var model: AppModel
    let selected: Bool
    @State private var hover = false

    var body: some View {
        let image = model.project.faceless?.shots.first.flatMap { model.thumbs.images[$0.id] }
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.15))
                if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: .fill) }
                else { Image(systemName: "film").foregroundStyle(.secondary) }
            }
            .frame(width: 48, height: 30)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? Theme.amber : .clear, lineWidth: 1.5))
            Text(model.project.title).font(.system(size: 11, weight: selected ? .semibold : .regular))
                .lineLimit(2).foregroundStyle(selected ? Color.primary : .secondary)
            Spacer(minLength: 0)
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 9).fill(selected ? Theme.wash : hover ? Color.primary.opacity(0.06) : .clear))
        .animation(Theme.quick, value: hover)
        .onHover { hover = $0 }
    }
}
