import ClipForgeCore
import SwiftUI

/// Shows what ClipForge can safely remove, by kind, and removes it.
struct CleanupSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var items: [Cleanup.Item]?
    @State private var chosen = Set(Cleanup.Item.Kind.allCases)
    @State private var freed: Int64?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "externaldrive.badge.minus").font(.largeTitle).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Free Up Space").font(.title2.weight(.semibold))
                    Text("Removes only files ClipForge can make again. Videos, scripts, voices, exports and looks stay.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            if let items {
                VStack(spacing: 0) {
                    ForEach(Cleanup.Item.Kind.allCases, id: \.self) { kind in
                        let these = items.filter { $0.kind == kind }
                        Toggle(isOn: Binding(get: { chosen.contains(kind) },
                                             set: { if $0 { chosen.insert(kind) } else { chosen.remove(kind) } })) {
                            HStack {
                                Text(kind.rawValue)
                                Spacer()
                                Text(these.isEmpty ? "None" : Cleanup.format(these.map(\.bytes).reduce(0, +)))
                                    .monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                        .disabled(these.isEmpty)
                        .padding(.vertical, 8)
                        Divider()
                    }
                }
                if let freed {
                    Label("Freed \(Cleanup.format(freed))", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
            } else {
                ProgressView("Looking…").frame(maxWidth: .infinity)
            }
            HStack {
                Spacer()
                Button(freed == nil ? "Cancel" : "Done") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Clean Up \(Cleanup.format(selected.map(\.bytes).reduce(0, +)))") {
                    freed = Cleanup.remove(selected)
                    scan()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selected.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 520)
        .task { scan() }
    }

    private var selected: [Cleanup.Item] { (items ?? []).filter { chosen.contains($0.kind) } }

    private func scan() { items = model.cleanupItems() }
}

extension AppModel {
    /// What can be removed now, keeping the open video's rendered pieces while
    /// it exports and any look still being built.
    func cleanupItems() -> [Cleanup.Item] {
        var extra = NSDocumentController.shared.recentDocumentURLs.filter { $0.pathExtension == "clipforge" }
        if let url = package?.url { extra.append(url) }
        let exporting = activity.running.contains { $0.title.hasPrefix("Export") }
        let skip: Set<URL> = exporting ? Set(package.map { [$0.url.standardizedFileURL] } ?? []) : []
        return Cleanup.find(projects: Cleanup.projects(extra: extra), skipCache: skip, building: projectPendingBuilds)
    }

    /// Look folders being built right now (any video).
    private var projectPendingBuilds: Set<String> {
        activity.running.contains { $0.title.hasPrefix("New look") }
            ? Set(((try? FileManager.default.contentsOfDirectory(atPath: LookCatalog.userRoot.path)) ?? []))
                .filter { !FileManager.default.fileExists(atPath: LookCatalog.userRoot.appendingPathComponent($0 + "/look.json").path) }
            : []
    }

    /// On launch: half-written files and old temporary files, quietly.
    func cleanUpQuietly() {
        Task.detached(priority: .background) {
            let items = Cleanup.find(projects: Cleanup.projects()).filter { $0.kind == .unfinished || $0.kind == .temporary }
            Cleanup.remove(items)
        }
    }
}
