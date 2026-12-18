import ClipForgeCore
import SwiftUI
import UniformTypeIdentifiers

/// "New Video": pick a skill, then describe the video (or import footage).
struct NewVideoView: View {
    @Bindable var model: AppModel
    @State private var chosen: Skill?
    @State private var faceless = false

    var body: some View {
        VStack(spacing: 0) {
            if faceless {
                FacelessForm(model: model) { faceless = false }
            } else if let skill = chosen {
                SkillForm(model: model, skill: skill) { chosen = nil }
            } else {
                gallery
            }
        }
        .frame(width: 820, height: 640)
        .onAppear { model.skillThumbnails.load(model.skills.skills, catalog: model.catalog) }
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
                    Text("New Video").font(.title.bold())
                    Text("A faceless video from an idea or a script, or graphics on your own footage.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { model.showNewVideo = false }.keyboardShortcut(.cancelAction)
            }
            ScrollView {
                HStack(spacing: 16) {
                    BigChoice(title: "Faceless video", icon: "film.stack",
                              text: "Narrated and captioned, in 16:9 and 9:16 at once. From an idea or your script, in \(model.looks?.look(model.channel.look)?.name ?? "your look").") {
                        faceless = true
                    }
                    if let th = model.skills.skill("talking-head") {
                        BigChoice(title: "Talking head", icon: "person.crop.rectangle",
                                  text: "Your footage with captions, zooms and graphics placed for you.") { chosen = th }
                    }
                }
                .padding(.bottom, 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Quick explainers").font(.headline)
                    Text("30 to 90 seconds from ready-made motion templates. Made in about a minute, no voice script needed.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 14, alignment: .top)], spacing: 14) {
                    ForEach(model.skills.skills.filter { $0.id != "talking-head" && $0.isReady }) { skill in
                        SkillCard(skill: skill, thumbnail: model.skillThumbnails.images[skill.id]) { chosen = skill }
                    }
                }
                .padding(2)
            }
        }
        .padding(28)
    }
}

/// A quick-explainer template: its real first frame, full bleed, with the
/// name over it and one line on what it's for.
struct SkillCard: View {
    let skill: Skill
    let thumbnail: NSImage?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .bottomLeading) {
                    preview
                    LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .center, endPoint: .bottom)
                    HStack(spacing: 6) {
                        Image(systemName: skill.icon).font(.system(size: 11, weight: .semibold))
                        Text(skill.name).font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(.white).padding(10)
                }
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(hovering ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: hovering ? 2 : 1))
                .scaleEffect(hovering ? 1.015 : 1)
                .shadow(color: .black.opacity(hovering ? 0.18 : 0.06), radius: hovering ? 10 : 4, y: 3)
                Text(Self.oneLine(skill.summary)).font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(2).multilineTextAlignment(.leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
        .help(skill.summary)
        .accessibilityLabel(skill.name)
        .accessibilityHint(skill.summary)
    }

    /// The first sentence of a summary.
    static func oneLine(_ s: String) -> String {
        guard let end = s.firstIndex(where: { ".!?".contains($0) }) else { return s }
        return String(s[...end])
    }

    @ViewBuilder private var preview: some View {
        if let thumbnail {
            Image(nsImage: thumbnail).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
        } else {
            ZStack {
                Rectangle().fill(Color.accentColor.gradient.opacity(0.35))
                Image(systemName: skill.icon).font(.system(size: 30, weight: .medium)).foregroundStyle(.secondary)
            }
        }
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

struct BigChoice: View {
    let title: String
    let icon: String
    let text: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: icon).font(.system(size: 28, weight: .medium)).foregroundStyle(Color.accentColor)
                    .frame(width: 40)
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.title3.bold())
                    Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 12).fill(.background.secondary))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(hovering ? Color.accentColor : Color.primary.opacity(0.08),
                                                                     lineWidth: hovering ? 2 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Idea or script, look, length and shapes for a new faceless video.
struct FacelessForm: View {
    @Bindable var model: AppModel
    let back: () -> Void
    @State private var r = FacelessRequest()
    @State private var look: LookChoice?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Button { back() } label: { Image(systemName: "chevron.left") }.buttonStyle(.borderless)
                Image(systemName: "film.stack").font(.title2).foregroundStyle(Color.accentColor)
                Text("Faceless video").font(.title2.bold())
                Spacer()
                Button("Cancel") { model.showNewVideo = false }.keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 8)
            Form {
                Section {
                    Picker("Start from", selection: $r.source) {
                        Text("An idea").tag(FacelessRequest.Source.idea)
                        Text("My script").tag(FacelessRequest.Source.script)
                    }
                    .pickerStyle(.segmented)
                    if r.source == .idea {
                        TextField("Idea", text: $r.idea, prompt: Text("Why we sleep, and what happens if we don't"), axis: .vertical)
                            .lineLimit(2...5)
                        Picker("Length", selection: $r.minutes) {
                            Text("45 seconds (a Short)").tag(0.75); Text("1 minute").tag(1.0); Text("3 minutes").tag(3.0)
                            Text("5 minutes").tag(5.0); Text("8 minutes").tag(8.0); Text("10 minutes").tag(10.0)
                            if ![0.75, 1, 3, 5, 8, 10].contains(r.minutes) { Text("\(Int(r.minutes)) minutes").tag(r.minutes) }
                        }
                    } else {
                        TextEditor(text: $r.script).font(.body).frame(minHeight: 140)
                        let words = r.script.split { $0.isWhitespace }.count
                        Text("\(words) words · about \(clock(Double(words) / ScriptWriter.wordsPerMinute * 60)). Start a chapter with ## Title.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    TextField("Title", text: $r.title, prompt: Text(r.source == .idea ? "Written for you" : "From the first line"))
                } footer: {
                    Text(r.source == .idea ? "Written by \(model.settings.model(for: .writing)?.name ?? model.settings.model(for: .planning)?.name ?? "no model yet: set one in Settings → Models"). You can edit every word afterwards." : "")
                }
                Section("Look") {
                    LookField(model: model, choice: $look)
                }
                Section("Shapes, captions and music") {
                    Toggle("16:9 for YouTube", isOn: shape(.landscape16x9))
                    Toggle("9:16 for Shorts and Reels", isOn: shape(.portrait9x16))
                    Picker("Captions", selection: $r.captions) {
                        ForEach(CaptionSettings.Style.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    Picker("Music", selection: $r.music) {
                        Text("The look's own").tag("look"); Text("None").tag("none")
                        ForEach(MusicBed.Mood.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0.rawValue) }
                    }
                    LabeledContent("Voice") {
                        VoicePicker(model: model, choice: Binding(
                            get: { r.voice ?? model.channel.voice ?? model.project.voice },
                            set: { r.voice = $0 }))
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Text("Voice, shots and pictures are made on this Mac; only the writing and shot design call your models.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Make Video") {
                    var req = r
                    if case .ready(let id) = look { req.look = id }
                    let studio: Studio.Style? = if case .studio(let s) = look { s } else { nil }
                    Task {
                        await model.createFaceless(req)
                        // A Studio style: the video starts in the default look and switches when the new one is built.
                        if let studio, model.project.kind == .faceless, model.errorMessage == nil {
                            model.makeStudioLook(studio, useIt: true)
                        }
                    }
                }
                    .keyboardShortcut(.defaultAction)
                    .disabled(r.source == .idea ? r.idea.trimmingCharacters(in: .whitespaces).isEmpty
                              : r.script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 24).padding(.vertical, 14)
        }
        .onAppear { r = model.newFacelessRequest(); look = .ready(r.look) }
    }

    private func shape(_ a: AspectPreset) -> Binding<Bool> {
        Binding(get: { r.formats.contains(a) },
                set: { on in if on { if !r.formats.contains(a) { r.formats.append(a) } } else if r.formats.count > 1 { r.formats.removeAll { $0 == a } } })
    }
}
