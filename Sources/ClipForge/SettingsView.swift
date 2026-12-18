import AVFoundation
import ClipForgeCore
import SwiftUI

struct SettingsView: View {
    @Bindable var model: AppModel
    @State private var tab = "General"

    private let tabs: [(String, String)] = [("General", "gearshape"), ("Channel", "play.rectangle"),
                                            ("Voices", "mic"), ("Models", "cpu")]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "gearshape.2.fill").font(.system(size: 26)).foregroundStyle(Theme.lavender)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Settings").font(.system(size: 24, weight: .bold))
                    Text("Configure models, voices, your channel and app preferences.").font(.callout).foregroundStyle(.secondary)
                }
            }
            // Big icon tabs, the chosen one in an orange box (owner's reference).
            HStack(spacing: 8) {
                ForEach(tabs, id: \.0) { t in
                    Button { tab = t.0 } label: {
                        VStack(spacing: 6) {
                            Image(systemName: t.1).font(.system(size: 20))
                            Text(t.0).font(.system(size: 12, weight: tab == t.0 ? .semibold : .regular))
                        }
                        .foregroundStyle(tab == t.0 ? Theme.ember : .primary.opacity(0.8))
                        .frame(maxWidth: .infinity, minHeight: 62)
                        .background(RoundedRectangle(cornerRadius: 10).fill(tab == t.0 ? Theme.ember.opacity(0.14) : .clear))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(tab == t.0 ? Theme.ember : .clear, lineWidth: 1.5))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.card)
                }
            }
            .padding(6).panel(radius: 14)
            Group {
                switch tab {
                case "Channel": ChannelSettings(model: model)
                case "Voices": VoicesSettings(model: model)
                case "Models": ModelsSettings(model: model)
                default: GeneralSettings()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(20)
        .frame(width: 720, height: 720)
    }
}

// MARK: - Voices

struct VoicesSettings: View {
    @Bindable var model: AppModel
    @State private var edgeReady = EdgeVoiceSetup.isInstalled
    @State private var edgeStatus = ""

    var body: some View {
        Form {
            if !edgeReady {
                Section {
                    HStack {
                        Label("The free Edge voice needs a one-time setup.", systemImage: "waveform.badge.plus")
                        Spacer()
                        Button(edgeStatus == "Setting up…" ? "Setting Up…" : "Set Up Free Voice") {
                            Task {
                                edgeStatus = "Setting up…"
                                do { try await EdgeVoiceSetup.install(); edgeReady = true; edgeStatus = ""
                                     await model.refreshVoices() }
                                catch { edgeStatus = "\(error)" }
                            }
                        }
                        .buttonStyle(.primary).disabled(edgeStatus == "Setting up…")
                    }
                    if !edgeStatus.isEmpty, edgeStatus != "Setting up…" {
                        Text(edgeStatus).font(.caption).foregroundStyle(.orange)
                    }
                } header: { Text("Free voice") }
            }
            Section {
                List {
                    ForEach(model.settings.speechFallbacks, id: \.self) { id in
                        HStack {
                            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                            Text(model.settings.engine(id)?.name ?? id)
                            Spacer()
                            if model.settings.engine(id)?.isReady != true {
                                Text("not ready").font(.caption).foregroundStyle(.orange)
                            }
                            Button("Remove", systemImage: "minus.circle") {
                                model.settings.speechFallbacks.removeAll { $0 == id }
                            }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                        }
                    }
                    .onMove { model.settings.speechFallbacks.move(fromOffsets: $0, toOffset: $1) }
                }
                .frame(minHeight: 90)
                Menu("Add Fallback") {
                    ForEach(model.settings.speechEngines.filter { !model.settings.speechFallbacks.contains($0.id) }) { e in
                        Button(e.name) { model.settings.speechFallbacks.append(e.id) }
                    }
                }
                .fixedSize()
            } header: {
                Text("Fallback order")
            } footer: {
                Text("When the project's voice fails (no key, quota, server down), these engines are tried in order with their default voice. Drag to reorder.")
                    .foregroundStyle(.secondary)
            }

            ForEach($model.settings.speechEngines) { $engine in
                EngineEditor(engine: $engine) {
                    model.settings.speechEngines.removeAll { $0.id == engine.id }
                    model.settings.speechFallbacks.removeAll { $0 == engine.id }
                } onChange: {
                    Task { await model.refreshVoices() }
                }
            }

            Section {
                Menu("Add Speech Engine") {
                    ForEach(SpeechEngine.Kind.allCases, id: \.self) { kind in
                        Button(kind.label) { add(kind) }
                    }
                }
                .fixedSize()
            } footer: {
                Text("“OpenAI-compatible speech API” covers any server with POST /audio/speech: OpenAI, Kokoro-FastAPI, LocalAI, Voice Studio and others.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func add(_ kind: SpeechEngine.Kind) {
        var n = 1
        while model.settings.engine("\(kind.rawValue)-\(n)") != nil { n += 1 }
        model.settings.speechEngines.append(SpeechEngine(
            id: "\(kind.rawValue)-\(n)", name: "\(kind.label) \(n)", kind: kind,
            baseURL: kind.hasBaseURL ? "http://127.0.0.1:8880/v1" : nil))
    }
}

struct EngineEditor: View {
    @Binding var engine: SpeechEngine
    var onDelete: () -> Void
    var onChange: () -> Void
    @State private var testStatus = ""
    @State private var player: AVAudioPlayer?

    var body: some View {
        Section {
            Toggle("On", isOn: $engine.enabled)
            TextField("Name", text: $engine.name)
            if engine.kind.hasBaseURL {
                TextField("Server", text: optional($engine.baseURL), prompt: Text("http://127.0.0.1:8880/v1"))
            }
            if engine.kind.hasModel {
                TextField("Model", text: optional($engine.model))
            }
            TextField("Default voice", text: optional($engine.defaultVoice))
            if engine.kind.needsKey || engine.kind == .openAISpeech {
                KeyField(account: engine.keychainAccount, env: $engine.keyEnv, onChange: onChange)
            }
            HStack {
                Button("Test Voice") { Task { await test() } }
                Text(testStatus).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                Button("Delete", role: .destructive, action: onDelete).buttonStyle(.borderless)
            }
        } header: {
            HStack {
                Text(engine.name)
                Text(engine.kind.label).foregroundStyle(.secondary)
                Spacer()
                Circle().fill(engine.isReady ? Color.green : Color.secondary.opacity(0.4)).frame(width: 7, height: 7)
            }
        }
        .onChange(of: engine) { onChange() }
    }

    private func test() async {
        testStatus = "Generating…"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clipforge-voice-test-\(UUID().uuidString)")
        do {
            let t0 = Date()
            let url = try await SpeechSynthesizer(engine: engine)
                .synthesize("This is \(engine.name), narrating for ClipForge.", voice: nil, to: dir)
            testStatus = String(format: "OK in %.1f s", Date().timeIntervalSince(t0))
            player = try AVAudioPlayer(contentsOf: url)
            player?.play()
        } catch {
            testStatus = "\(error)"
        }
    }
}

// MARK: - Models

struct ModelsSettings: View {
    @Bindable var model: AppModel
    @State private var builderModels: [String] = []

    var body: some View {
        Form {
            Section {
                ForEach(ModelTask.allCases) { task in
                    Picker(task.label, selection: route(task)) {
                        Text("None").tag("")
                        ForEach(model.settings.models.filter { $0.enabled && (!task.needsVision || $0.vision) }) { p in
                            Text(p.isReady ? p.name : "\(p.name) (not ready)").tag(p.id)
                        }
                    }
                }
                Picker("Builds new styles", selection: Binding(get: { model.settings.studioBuilder ?? "" },
                                                               set: { model.settings.studioBuilder = $0.isEmpty ? nil : $0
                                                                      model.settings.studioBuilderModel = nil }))
                {
                    Text("Automatic (Claude Code first)").tag("")
                    ForEach(model.settings.models.filter { $0.enabled && !$0.baseURL.contains("127.0.0.1") && !$0.baseURL.contains("localhost") }) { p in
                        Text(p.isReady ? p.name : "\(p.name) (not ready)").tag(p.id)
                    }
                }
                if let builder = model.settings.studioBuilder.flatMap({ model.settings.model($0) }) {
                    Picker("Style builder model", selection: Binding(get: { model.settings.studioBuilderModel ?? "" },
                                                                    set: { model.settings.studioBuilderModel = $0.isEmpty ? nil : $0 })) {
                        Text(builder.agent.map { "\($0.label)'s default" } ?? "Same as above (\(builder.model))").tag("")
                        ForEach(builderModels, id: \.self) { Text(builder.agent != nil ? AgentCLI.displayName($0) : $0).tag($0) }
                    }
                    .task(id: builder.id) {
                        if let agent = builder.agent { builderModels = await agent.models().map(\.id) }
                        else if let e = builder.endpoint { builderModels = (try? await ModelClient(e).availableModels().map(\.id)) ?? [] }
                    }
                }
            } header: {
                Text("Which model does what")
            } footer: {
                Text("Each task can use a different model, local or cloud. Vision review needs a model that accepts images. Building a new style works best with Claude Code; if the chosen builder can't run, the next available one takes over.")
                    .foregroundStyle(.secondary)
            }

            ForEach($model.settings.models) { $profile in
                ModelEditor(profile: $profile) {
                    model.settings.models.removeAll { $0.id == profile.id }
                }
            }

            Section {
                Button("Add Model") {
                    var n = 1
                    while model.settings.model("custom-\(n)") != nil { n += 1 }
                    model.settings.models.append(ModelProfile(id: "custom-\(n)", name: "Custom model \(n)",
                                                              baseURL: "http://127.0.0.1:8080/v1", model: "",
                                                              vision: false, needsKey: false))
                }
            } footer: {
                Text("OpenAI-compatible covers OpenAI, NVIDIA NIM, OpenRouter, Gemini, Ollama, LM Studio, llama.cpp and MLX servers.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func route(_ task: ModelTask) -> Binding<String> {
        Binding(get: { model.settings.taskModels[task.rawValue] ?? "" },
                set: { model.settings.taskModels[task.rawValue] = $0.isEmpty ? nil : $0 })
    }
}

struct ModelEditor: View {
    @Binding var profile: ModelProfile
    var onDelete: () -> Void
    @State private var testStatus = ""

    var body: some View {
        Section {
            // The key, only until it's saved (or found in the environment).
            if let agent = profile.agent {
                Label(agent.isInstalled ? "Uses your \(agent.label) sign-in and plan. No API key needed."
                                        : "Install \(agent.label) and sign in to it, then turn this on.",
                      systemImage: agent.isInstalled ? "person.crop.circle.badge.checkmark" : "arrow.down.circle")
                    .font(.callout).foregroundStyle(.secondary)
            } else if profile.needsKey, profile.apiKey == nil {
                KeyField(account: profile.keychainAccount, env: $profile.keyEnv, onChange: { keyVersion += 1 }, showEnv: false)
            }
            Picker("Model", selection: Binding(get: { profile.model }, set: { choose($0) })) {
                if !available.contains(profile.model) {
                    Text(profile.model.isEmpty ? "Choose a model" : profile.model).tag(profile.model)
                }
                ForEach(groupedModels, id: \.0) { group, ids in
                    Section(group) {
                        ForEach(ids, id: \.self) { id in
                            Text(profile.kind == .agent ? AgentCLI.displayName(id) : id).tag(id)
                        }
                    }
                }
            }
            .disabled(available.isEmpty && profile.model.isEmpty)
            if !listStatus.isEmpty {
                Text(listStatus).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            DisclosureGroup("Advanced") {
                Toggle("Vision models only in the list", isOn: $visionOnly)
                TextField("Name", text: $profile.name)
                Picker("API", selection: $profile.kind) {
                    ForEach(ModelProfile.Kind.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                TextField("Server", text: $profile.baseURL)
                TextField("Model ID", text: $profile.model)
                Toggle("Accepts images (vision)", isOn: $profile.vision)
                Toggle("Needs an API key", isOn: $profile.needsKey)
                if profile.needsKey {
                    KeyField(account: profile.keychainAccount, env: $profile.keyEnv, onChange: { keyVersion += 1 })
                }
                HStack {
                    Button("Test") { Task { await test() } }
                    Button("Reload Models") { Task { await loadModels() } }
                    Text(testStatus).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    Spacer()
                    Button("Delete", role: .destructive, action: onDelete).buttonStyle(.borderless)
                }
            }
            .task(id: "\(profile.baseURL)|\(profile.isReady)|\(keyVersion)") { if profile.isReady { await loadModels() } }
        } header: {
            HStack {
                Circle().fill(profile.isReady ? Color.green : Color.secondary.opacity(0.4)).frame(width: 7, height: 7)
                Text(providerName)
                Spacer()
                Toggle("On", isOn: $profile.enabled).labelsHidden().toggleStyle(.switch).controlSize(.mini)
            }
        }
    }

    @State private var keyVersion = 0

    /// "NVIDIA", "OpenRouter"… from the server, else the profile's name.
    private var providerName: String {
        let host = URL(string: profile.baseURL)?.host ?? ""
        for (k, v) in [("nvidia", "NVIDIA"), ("openrouter", "OpenRouter"), ("googleapis", "Google Gemini"),
                       ("anthropic", "Anthropic"), ("openai.com", "OpenAI")] where host.contains(k) { return v }
        if host == "127.0.0.1" || host == "localhost" { return profile.name }
        return profile.name
    }

    @State private var offered: [ModelClient.Offered] = []
    /// Only models that take images: ClipForge needs vision for shot design and review.
    @State private var visionOnly = true
    private var available: [String] {
        offered.filter { !visionOnly || $0.vision || profile.kind == .agent }.map(\.id)
    }
    @State private var listStatus = ""

    /// Models by maker ("nvidia/…", "meta/…"), the maker's name as the heading.
    private var groupedModels: [(String, [String])] {
        if profile.kind == .agent { return [("Models", available)] }
        let groups = Dictionary(grouping: available) { id in id.contains("/") ? String(id.split(separator: "/")[0]) : "Models" }
        return groups.keys.sorted().map { ($0, groups[$0]!) }
    }

    private func choose(_ id: String) {
        let oldShort = profile.model.split(separator: "/").last.map(String.init) ?? profile.model
        profile.model = id
        if profile.kind == .agent { return }
        profile.vision = offered.first { $0.id == id }?.vision ?? ModelClient.looksVisual(id)
        // Keep the name in step with the model when it was named after it.
        let host = URL(string: profile.baseURL)?.host ?? ""
        let provider = host.contains("nvidia") ? "NVIDIA" : host.contains("openrouter") ? "OpenRouter"
            : host.contains("google") ? "Google" : host.contains("anthropic") ? "Anthropic" : host.contains("openai") ? "OpenAI" : ""
        let short = id.split(separator: "/").last.map(String.init) ?? id
        if profile.name.isEmpty || profile.name.lowercased().contains(oldShort.lowercased().prefix(8))
            || profile.name.lowercased().contains("nemotron") || profile.name.hasPrefix("Custom model") {
            profile.name = provider.isEmpty ? short : "\(short) (\(provider))"
        }
    }

    private func loadModels() async {
        guard let endpoint = profile.endpoint else { listStatus = "Bad server address"; return }
        listStatus = "Loading the list…"
        do {
            offered = try await ModelClient(endpoint).availableModels()
            listStatus = offered.isEmpty ? "This server lists no models." : ""
        } catch {
            listStatus = "Couldn't load the list: \(error)"
        }
    }

    private func test() async {
        guard let endpoint = profile.endpoint else { testStatus = "Bad server address"; return }
        testStatus = "Asking…"
        let t0 = Date()
        do {
            let reply = try await ModelClient(endpoint).complete(
                system: "Reply with JSON only.", messages: [ChatMessage(.user, "Reply with {\"ok\": true}.")],
                maxTokens: 400, json: true)
            testStatus = String(format: "OK in %.1f s: %@", Date().timeIntervalSince(t0), String(reply.prefix(60)))
        } catch {
            testStatus = "\(error)"
        }
    }
}

// MARK: - Keys

/// A key saved to the Keychain, with the environment variable used when there is none.
struct KeyField: View {
    let account: String
    @Binding var env: String?
    var onChange: () -> Void
    var showEnv = true
    @State private var key = ""
    @State private var stored = false

    var body: some View {
        HStack {
            SecureField("API key", text: $key, prompt: Text(stored ? "Saved in Keychain" : envPrompt))
            Button("Save") {
                try? Secrets.set(key.trimmingCharacters(in: .whitespacesAndNewlines), account: account)
                key = ""; stored = true; onChange()
            }
            .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
            if stored {
                Button("Remove", role: .destructive) {
                    try? Secrets.remove(account: account); stored = false; onChange()
                }
            }
        }
        .onAppear { stored = Secrets.isStoredInKeychain(account) }
        if showEnv {
            TextField("Or environment variable", text: optional($env), prompt: Text("e.g. GEMINI_API_KEY"))
                .font(.callout)
        }
    }

    private var envPrompt: String {
        if let env, ProcessInfo.processInfo.environment[env] != nil { return "Using $\(env)" }
        return "Paste your key"
    }
}

/// Edits an optional string as text; empty means nil.
func optional(_ binding: Binding<String?>) -> Binding<String> {
    Binding(get: { binding.wrappedValue ?? "" },
            set: { binding.wrappedValue = $0.isEmpty ? nil : $0 })
}

struct GeneralSettings: View {
    @AppStorage(Appearance.key) private var appearance = Appearance.dark

    var body: some View {
        Form {
            Section {
                Picker("Appearance", selection: $appearance) {
                    ForEach(Appearance.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("System follows your Mac's light or dark setting. Video previews and exports are unaffected.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
