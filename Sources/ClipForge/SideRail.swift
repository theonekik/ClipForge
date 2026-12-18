import ClipForgeCore
import SwiftUI

/// The slim rail on the left: where you are, and background work at a glance.
struct SideRail: View {
    @Bindable var model: AppModel
    @State private var showActivity = false

    var body: some View {
        VStack(spacing: 6) {
            item("Home", "house", .home).keyboardShortcut("h", modifiers: [.command, .shift]).help("Home (⇧⌘H)")
            item("Video", "play.rectangle", .video).disabled(model.package == nil).opacity(model.package == nil ? 0.35 : 1)
            item("Styles", "paintpalette", .styles).help("Every look and style")
            Button { model.showNewVideo = true } label: { RailLabel(title: "New", icon: "plus", selected: false) }
                .buttonStyle(.plain).help("Start a new video (⌘N)")
            Spacer()
            activity
            SettingsLink { RailLabel(title: "Settings", icon: "gearshape", selected: false) }
                .buttonStyle(.plain)
        }
        .padding(.vertical, 12)
        .frame(width: 72)
        .background(.background.secondary)
    }

    private func item(_ title: String, _ icon: String, _ page: AppModel.Page) -> some View {
        Button { model.page = page } label: { RailLabel(title: title, icon: icon, selected: model.page == page) }
            .buttonStyle(.plain)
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
            .frame(width: 60, height: 50)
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
        VStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 16, weight: selected ? .semibold : .regular))
            Text(title).font(.system(size: 10, weight: selected ? .semibold : .regular))
        }
        .foregroundStyle(selected ? Theme.ember : hover ? Color.primary : Color.secondary)
        .frame(width: 60, height: 50)
        .background(RoundedRectangle(cornerRadius: 12).fill(selected ? Theme.wash : hover ? Color.primary.opacity(0.05) : .clear))
        .scaleEffect(hover && !selected ? 1.04 : 1)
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
                    Text("Styles").font(.system(size: 28, weight: .bold))
                    Text("Ready looks make a video in minutes. Studio styles are built once on your Mac, then ready for every video.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if model.package != nil, model.project.kind == .faceless, let choice {
                    Button(action: { apply(choice) }) {
                        Label(applyTitle(choice), systemImage: "wand.and.stars")
                    }
                    .buttonStyle(.primaryLarge)
                    .disabled(!canApply(choice))
                }
            }
            .padding(.horizontal, 28).padding(.top, 24).padding(.bottom, 4)
            LookGallery(model: model, choice: $choice, wide: true)
        }
        .onAppear { if let id = model.project.faceless?.look, model.package != nil { choice = .ready(id) } }
    }

    private func applyTitle(_ c: LookChoice) -> String {
        if case .studio = c { return "Build for “\(model.project.title)”" }
        return "Use in “\(model.project.title)”"
    }

    private func canApply(_ c: LookChoice) -> Bool {
        switch c {
        case .ready(let id): id != model.project.faceless?.look
        case .studio: Studio.claudePath != nil && model.project.faceless?.voiceTrack != nil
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
