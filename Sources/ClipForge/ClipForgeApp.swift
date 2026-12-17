import AppKit
import ClipForgeCore
import SwiftUI
import UniformTypeIdentifiers

@main
struct ClipForgeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("ClipForge", id: "main") {
            ContentView(model: model)
                .frame(minWidth: 1100, minHeight: 640)
        }
        .defaultSize(width: 1440, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Project…") { newProject() }.keyboardShortcut("n")
                Button("Open Project…") { openProject() }.keyboardShortcut("o")
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save") { model.saveNow() }.keyboardShortcut("s")
            }
            CommandMenu("Video") {
                Button("Export") { model.export() }.keyboardShortcut("e").disabled(model.isExporting)
                Button("Narrate Changed Scenes") { Task { await model.narrateAll() } }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                Divider()
                Button("Show Last Export in Finder") { model.revealLastExport() }.disabled(model.lastExport == nil)
            }
        }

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

extension UTType {
    static let clipForgeProject = UTType(exportedAs: "app.clipforge.project", conformingTo: .package)
}

struct SettingsView: View {
    @Bindable var model: AppModel
    @State private var fishKey = ""
    @State private var fishStored = Secrets.isStoredInKeychain(.fishAudio)
    @State private var status = ""

    var body: some View {
        Form {
            Section {
                SecureField("API key", text: $fishKey, prompt: Text(fishStored ? "Saved in Keychain" : "Paste your key"))
                HStack {
                    Button("Save to Keychain") {
                        do {
                            try Secrets.set(fishKey.trimmingCharacters(in: .whitespacesAndNewlines), for: .fishAudio)
                            fishKey = ""; fishStored = true; status = "Saved."
                            Task { await model.refreshVoices() }
                        } catch { status = "Couldn't save: \(error.localizedDescription)" }
                    }
                    .disabled(fishKey.trimmingCharacters(in: .whitespaces).isEmpty)
                    if fishStored {
                        Button("Remove", role: .destructive) {
                            try? Secrets.remove(.fishAudio); fishStored = false; status = "Removed."
                            Task { await model.refreshVoices() }
                        }
                    }
                    Spacer()
                    Text(status).foregroundStyle(.secondary)
                }
            } header: {
                Text("Fish Audio")
            } footer: {
                Text("Your trained Fish Audio voices appear in the voice menu. Keys are stored in the macOS Keychain, never in project files.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .padding(.vertical)
    }
}
