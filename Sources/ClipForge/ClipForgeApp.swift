import AppKit
import ClipForgeCore
import SwiftUI
import UniformTypeIdentifiers

@main
struct ClipForgeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()
    @AppStorage(Appearance.key) private var appearance = Appearance.system

    var body: some Scene {
        Window("ClipForge", id: "main") {
            ContentView(model: model)
                .frame(minWidth: 1100, minHeight: 640)
                .onAppear { appearance.apply() }
                .onChange(of: appearance) { appearance.apply() }
        }
        .defaultSize(width: 1440, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Video…") { model.showNewVideo = true }.keyboardShortcut("n")
                Button("New Empty Project…") { newProject() }.keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Open Project…") { openProject() }.keyboardShortcut("o")
            }
            CommandGroup(after: .appSettings) {
                Button("Free Up Space…") { model.showCleanup = true }
                Button("AI Usage for This Video…") { model.showUsage = true }.disabled(model.package == nil)
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save") { model.saveNow() }.keyboardShortcut("s")
            }
            CommandMenu("Video") {
                Button("Export") { model.export() }.keyboardShortcut("e").disabled(model.isExporting)
                Button("Narrate Changed Scenes") { Task { await model.narrateAll() } }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                Button("Review Frames with Vision Model") { model.reviewFrames() }
                    .keyboardShortcut("r", modifiers: [.command, .option])
                    .disabled(model.isReviewing)
                Divider()
                Button("Show Last Export in Finder") { model.revealLastExport() }.disabled(model.lastExport == nil)
            }
        }

        Window("Library", id: "library") {
            LibraryView(model: model).frame(minWidth: 760, minHeight: 420)
        }
        .defaultSize(width: 980, height: 560)
        .keyboardShortcut("l", modifiers: [.command, .shift])

        Settings {
            SettingsView(model: model)
        }
    }

    private func newProject() {
        let panel = NSSavePanel()
        panel.title = "New ClipForge Project"
        panel.nameFieldStringValue = "Untitled.clipforge"
        panel.allowedContentTypes = [.clipForgeProject]
        if panel.runModal() == .OK, let url = panel.url { model.create(at: url) }
    }

    private func openProject() {
        let panel = NSOpenPanel()
        panel.title = "Open ClipForge Project"
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.treatsFilePackagesAsDirectories = false
        panel.allowedContentTypes = [.clipForgeProject, .folder]
        if panel.runModal() == .OK, let url = panel.url { model.open(url) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Run as a regular app even when launched as a bare executable (swift run).
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }
}

/// System, Light or Dark, set in Settings → General.
enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark
    static let key = "appearance"
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    func apply() {
        NSApp.appearance = switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

extension UTType {
    static let clipForgeProject = UTType(exportedAs: "app.clipforge.project", conformingTo: .package)
}
