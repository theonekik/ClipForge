import AppKit
import ClipForgeCore
import SwiftUI
import UniformTypeIdentifiers

@main
struct ClipForgeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()
    @AppStorage(Appearance.key) private var appearance = Appearance.dark

    var body: some Scene {
        Window("ClipForge Studio", id: "main") {
            ContentView(model: model)
                .frame(minWidth: 1100, minHeight: 640)
                .onAppear { appearance.apply() }
                .onChange(of: appearance) { appearance.apply() }
        }
        .defaultSize(width: 1440, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Video…") { model.showNewVideo = true }.keyboardShortcut("n")
                Button("Open Video…") { openProject() }.keyboardShortcut("o")
            }
            CommandGroup(after: .appSettings) {
                Button("Free Up Space…") { model.showCleanup = true }
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save") { model.saveNow() }.keyboardShortcut("s").disabled(model.package == nil)
            }
            CommandGroup(before: .toolbar) {
                Button("Home") { model.closeProject() }.keyboardShortcut("h", modifiers: [.command, .shift])
                Button("Styles") { model.page = .styles }.keyboardShortcut("y", modifiers: [.command, .shift])
                Divider()
            }
            CommandMenu("Video") {
                let open = model.package != nil
                let faceless = model.project.kind == .faceless
                let exported = faceless && !model.facelessExports.isEmpty
                Button("Export") { model.export() }.keyboardShortcut("e").disabled(!open || model.isExporting)
                Button("Show Last Export in Finder") { model.revealLastExport() }.disabled(model.lastExport == nil)
                Divider()
                Button("Make YouTube Thumbnails") { model.page = .video; model.makeStills(carousel: false) }
                    .disabled(!exported)
                Button("Make Instagram Carousel (Moving)") { model.page = .video; model.makeStills(carousel: true, live: true) }
                    .disabled(!exported)
                Button("Make Instagram Carousel (Still)") { model.page = .video; model.makeStills(carousel: true) }
                    .disabled(!exported)
                Divider()
                Button("AI Usage for This Video…") { model.showUsage = true }.disabled(!open)
                if open && model.project.kind == .explainer {
                    Divider()
                    Button("Narrate Changed Scenes") { Task { await model.narrateAll() } }
                        .keyboardShortcut("r", modifiers: [.command, .shift])
                        .disabled(model.staleNarrationCount == 0)
                    Button("Review Frames with Vision Model") { model.reviewFrames() }
                        .keyboardShortcut("r", modifiers: [.command, .option])
                        .disabled(model.isReviewing)
                }
            }
        }

        Settings {
            SettingsView(model: model).studioSurface()
        }
    }

    private func openProject() {
        let panel = NSOpenPanel()
        panel.title = "Open a ClipForge Video"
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
    static let key = "appearance.studio"  // new key in 0.7.0: dark is the default look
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
