import ClipForgeCore
import SwiftUI
import UniformTypeIdentifiers

/// "New Video": pick a skill, then describe the video (or import footage).
struct NewVideoView: View {
    @Bindable var model: AppModel
    @State private var chosen: Skill?

    var body: some View {
        VStack(spacing: 0) {
            if let skill = chosen {
                SkillForm(model: model, skill: skill) { chosen = nil }
            } else {
                gallery
            }
        }
        .frame(width: 760, height: 560)
        .disabled(model.busyStatus != nil)
        .overlay {
            if let status = model.busyStatus {
                VStack(spacing: 14) {
                    ProgressView().controlSize(.large)
                    Text(status).font(.headline)
                    Text("You can keep using your Mac; this runs in the background.").font(.callout).foregroundStyle(.secondary)
                }
                .padding(32)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
    }

    private var gallery: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("New Video").font(.largeTitle.bold())
                    Text("Choose a skill. Each one is a way of making a video, with its own look and rules.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { model.showNewVideo = false }.keyboardShortcut(.cancelAction)
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 14)], spacing: 14) {
                    ForEach(model.skills.skills) { skill in
                        SkillCard(skill: skill) { chosen = skill }
                    }
                }
                .padding(2)
            }
        }
        .padding(28)
    }
}

struct SkillCard: View {
    let skill: Skill
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: skill.icon).font(.system(size: 26, weight: .medium))
                        .foregroundStyle(skill.isReady ? Color.accentColor : Color.secondary)
                        .frame(width: 34, height: 34)
                    Spacer()
                    if !skill.isReady {
                        Text("Coming soon").font(.caption.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 3)
                            .background(.quaternary, in: Capsule())
                    } else if skill.mode == .talkingHead {
                        Text("Your video").font(.caption.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.15), in: Capsule())
                    }
                }
                Text(skill.name).font(.title3.bold())
                Text(skill.summary).font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 170, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 14).fill(.background.secondary))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(hovering && skill.isReady ? Color.accentColor : .clear, lineWidth: 2))
            .contentShape(RoundedRectangle(cornerRadius: 14))
            .opacity(skill.isReady ? 1 : 0.55)
        }
        .buttonStyle(.plain)
        .disabled(!skill.isReady)
        .onHover { hovering = $0 }
    }
}

/// The details for one skill.
struct SkillForm: View {
    @Bindable var model: AppModel
    let skill: Skill
    let back: () -> Void

    @State private var idea = ""
    @State private var haveScript = false
    @State private var script = ""
    @State private var seconds = 45
    @State private var aspect: AspectPreset = .landscape16x9
    @State private var video: URL?
    @State private var speaker = ""
    @State private var suggest = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Button { back() } label: { Image(systemName: "chevron.left") }.buttonStyle(.borderless)
                Image(systemName: skill.icon).font(.title2).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(skill.name).font(.title2.bold())
                    Text(skill.summary).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                Button("Cancel") { model.showNewVideo = false }.keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 8)

            Form {
                if skill.mode == .talkingHead { talkingHeadFields } else { explainerFields }
                Section {
                    Picker("Format", selection: $aspect) {
                        ForEach(AspectPreset.allCases) { Text($0.label).tag($0) }
                    }
                }
                rulesSection
            }
            .formStyle(.grouped)

            HStack {
                Text(modelsLine).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if skill.mode == .explainer {
                    Button("Start Blank") { model.createBlank(skill: skill, aspect: aspect) }
                }
                Button(skill.mode == .talkingHead ? "Import and Transcribe" : "Create Video") { create() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canCreate)
            }
            .padding(.horizontal, 24).padding(.vertical, 14)
        }
        .onAppear { aspect = skill.defaultAspect; idea = "" }
    }

    @ViewBuilder private var explainerFields: some View {
        Section {
            TextField("What is the video about?", text: $idea, prompt: Text(skill.examplePrompt ?? "Your idea"), axis: .vertical)
                .lineLimit(2...4)
            Toggle("I already have a script", isOn: $haveScript)
            if haveScript {
                TextEditor(text: $script).frame(minHeight: 110).font(.body)
            } else {
                Picker("Length", selection: $seconds) {
                    Text("30 seconds").tag(30); Text("45 seconds").tag(45); Text("1 minute").tag(60)
                    Text("90 seconds").tag(90); Text("2 minutes").tag(120)
                }
            }
        } header: {
            Text("Idea")
        } footer: {
            Text(haveScript ? "Each paragraph becomes a scene." : "The script is written for you, then each beat gets a scene. You can edit everything afterwards.")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var talkingHeadFields: some View {
        Section {
            HStack {
                if let video {
                    Image(systemName: "film").foregroundStyle(Color.accentColor)
                    Text(video.lastPathComponent).lineLimit(1)
                } else {
                    Text("No video chosen").foregroundStyle(.secondary)
                }
                Spacer()
                Button(video == nil ? "Choose Video…" : "Change…") { chooseVideo() }
            }
            TextField("Your name", text: $speaker, prompt: Text("For the lower third"))
            Toggle("Suggest supporting graphics", isOn: $suggest)
        } header: {
            Text("Your video")
        } footer: {
            Text("ClipForge copies the video into the project and transcribes it on this Mac for word-timed captions. Graphics are suggested by your scene-planning model, or by built-in rules if none is set up.")
                .foregroundStyle(.secondary)
        }
    }

    private var rulesSection: some View {
        Section("How this skill works") {
            ForEach(skill.rules, id: \.self) { rule in
                Label(rule, systemImage: "checkmark").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var modelsLine: String {
        if skill.mode == .talkingHead {
            return "Graphics: \(model.settings.model(for: .planning)?.name ?? "built-in rules")"
        }
        let writer = model.settings.model(for: .writing)?.name ?? "none"
        let planner = model.settings.model(for: .planning)?.name ?? "none"
        return haveScript ? "Scenes: \(planner)" : "Script: \(writer) · Scenes: \(planner)"
    }

    private var canCreate: Bool {
        if skill.mode == .talkingHead { return video != nil }
        return haveScript ? !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          : !idea.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func chooseVideo() {
        let panel = NSOpenPanel()
        panel.title = "Choose your video"
        panel.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie]
        if panel.runModal() == .OK { video = panel.url }
    }

    private func create() {
        if skill.mode == .talkingHead, let video {
            Task { await model.createTalkingHead(video: video, aspect: aspect, speaker: speaker, suggest: suggest) }
        } else {
            let request = ExplainerGenerator.Request(
                skill: skill, idea: idea.isEmpty ? String(script.prefix(60)) : idea,
                script: haveScript ? script : nil, targetSeconds: seconds, aspect: aspect,
                voice: model.project.kind == .explainer ? model.project.voice : VoiceChoice(engine: "edge"))
            Task { await model.createExplainer(request) }
        }
    }
}
