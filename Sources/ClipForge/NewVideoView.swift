import ClipForgeCore
import SwiftUI
import UniformTypeIdentifiers

/// "New Video": pick a skill, then describe the video (or import footage).
struct NewVideoView: View {
    @Bindable var model: AppModel
    @State private var chosen: Skill?
    @State private var faceless: Bool

    init(model: AppModel) {
        self.model = model
        _faceless = State(initialValue: model.newVideoLook != nil)
        // Started from a Home card for one kind of video.
        _chosen = State(initialValue: model.newVideoSkill.flatMap { model.skills.skill($0) })
    }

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
        .onAppear { model.skillThumbnails.load(model.skills.skills, catalog: model.catalog); model.newVideoSkill = nil }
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
    @State private var pitches: [ScriptShootout.Pitch]?
    @State private var writers: [ModelProfile] = []
    @State private var pitchStatus: String?
    @State private var failure: String?
    @State private var pitchTask: Task<Void, Never>?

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
                            Text("45 seconds (a Short)").tag(0.75); Text("1 minute").tag(1.0); Text("2 minutes").tag(2.0)
                            Text("3 minutes").tag(3.0); Text("5 minutes").tag(5.0); Text("9 minutes").tag(9.0); Text("12 minutes").tag(12.0)
                            if ![0.75, 1, 2, 3, 5, 9, 12].contains(r.minutes) { Text("\(Int(r.minutes)) minutes").tag(r.minutes) }
                        }
                    } else {
                        TextEditor(text: $r.script).font(.body).frame(minHeight: 140)
                        let words = r.script.split { $0.isWhitespace }.count
                        Text("\(words) words · about \(clock(Double(words) / ScriptWriter.wordsPerMinute * 60)). Start a chapter with ## Title.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    TextField("Title", text: $r.title, prompt: Text(r.source == .idea ? "Written for you" : "From the first line"))
                } footer: {
                    Text(r.source == .idea ? (r.pitch != nil ? "Written by \(r.pitchWriter?.name ?? "the pitch's model"), from the pitch you chose. " : "Written by \(model.settings.model(for: .writing)?.name ?? model.settings.model(for: .planning)?.name ?? "no model yet: set one in Settings → Models"). ") + "If a model fails, the next one takes over. You can edit every word afterwards." : "")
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
            if let failure {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(failure).font(.callout).textSelection(.enabled).lineLimit(4)
                    Spacer()
                    Button { self.failure = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
                .padding(.horizontal, 24).padding(.top, 8)
            }
            HStack {
                Text("Voice, shots and pictures are made on this Mac; only the writing and shot design call your models.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if r.source == .idea {
                    Button("Write Directly") { make() }
                        .help("Skip the shoot-out: the writing model writes the script on its own")
                        .disabled(r.idea.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button { pitch() } label: { Label("Pitch Scripts", systemImage: "sparkles") }
                        .buttonStyle(.primary)
                        .keyboardShortcut(.defaultAction)
                        .disabled(r.idea.trimmingCharacters(in: .whitespaces).isEmpty)
                        .help("Up to 3 of your models pitch the video and score each other. You pick one.")
                } else {
                    Button("Make Video") { make() }
                        .buttonStyle(.primary)
                        .keyboardShortcut(.defaultAction)
                        .disabled(r.script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 14)
        }
        .overlay {
            if pitches != nil || pitchStatus != nil {
                PitchBoard(pitches: pitches ?? [], status: pitchStatus) { chosen in
                    r.pitch = chosen
                    r.pitchWriter = writers.first { ScriptShootout.key($0) == chosen.profileID }
                    r.pitchBackups = (pitches ?? []).filter { $0.id != chosen.id }
                        .compactMap { p in writers.first { ScriptShootout.key($0) == p.profileID } }
                    if r.title.trimmingCharacters(in: .whitespaces).isEmpty { r.title = chosen.title }
                    pitches = nil
                    make()
                } back: {
                    pitchTask?.cancel(); pitches = nil; pitchStatus = nil
                }
                .background(.ultraThinMaterial)
            }
        }
        .onAppear {
            r = model.newFacelessRequest(); look = .ready(r.look)
            // Started from the Styles page: that style is already chosen.
            if let picked = model.newVideoLook {
                look = picked
                if case .ready(let id) = picked { r.look = id }
                model.newVideoLook = nil
            }
            if let m = model.newVideoMinutes { r.minutes = m; model.newVideoMinutes = nil
            }
        }
    }

    private func pitch() {
        pitchStatus = "Finding your writers"
        pitchTask = Task {
            let shootout = ScriptShootout(settings: model.settings)
            writers = await shootout.contenders()
            do {
                let lookName = model.looks?.look(r.look)?.name ?? ""
                let result = try await shootout.run(.init(idea: r.idea, minutes: r.minutes, audience: model.channel.audience,
                                                          lookName: lookName), profiles: writers, status: { s in
                    await MainActor.run { if !s.contains("couldn't") { pitchStatus = s } }
                }, arrived: { list in
                    await MainActor.run { if !Task.isCancelled { pitches = list } }
                })
                if !Task.isCancelled { pitches = result; pitchStatus = nil }
            } catch {
                pitchStatus = nil
                if !Task.isCancelled { pitches = nil; failure = "The shoot-out didn't work: \(error)" }
            }
        }
    }

    private func make() {
                    var req = r
                    if case .ready(let id) = look { req.look = id }
                    let studio: Studio.Style? = if case .studio(let s) = look { s } else { nil }
                    failure = nil
                    Task {
                        await model.createFaceless(req, preparedStyle: studio?.isPrepared == true ? studio : nil)
                        // Show a failure here, in the sheet, with everything you typed kept.
                        if let e = model.errorMessage, model.showNewVideo { failure = e; model.errorMessage = nil; return }
                        // A Studio style: the video starts in the default look and switches when the new one is built.
                        if let studio, model.project.kind == .faceless, model.errorMessage == nil {
                            model.makeStudioLook(studio, useIt: true)
                        }
                    }
    }

    private func shape(_ a: AspectPreset) -> Binding<Bool> {
        Binding(get: { r.formats.contains(a) },
                set: { on in if on { if !r.formats.contains(a) { r.formats.append(a) } } else if r.formats.count > 1 { r.formats.removeAll { $0 == a } } })
    }
}

/// The shoot-out's result: each pitch with its scores, hook and plan. Pick one to make it.
struct PitchBoard: View {
    let pitches: [ScriptShootout.Pitch]
    let status: String?
    let choose: (ScriptShootout.Pitch) -> Void
    let back: () -> Void
    @State private var hovered: String?
    @State private var showAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Button(action: back) { Image(systemName: "chevron.left") }.buttonStyle(.borderless)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Script shoot-out").font(.title2.bold())
                    Text(status ?? (showAll || pitches.count < 2 ? "Each model scored the others without knowing whose pitch was whose."
                                    : "The top pitch, scored blind by the other models on hook and content equally. Continue, or compare the others."))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if status != nil { ProgressView().controlSize(.small) }
            }
            if status != nil {
                // Pitches show as they arrive; empty slots wait for the rest.
                HStack(alignment: .top, spacing: 14) {
                    ForEach(pitches) { p in card(p, best: false, waiting: true) }
                    ForEach(0..<max(0, 3 - pitches.count), id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 14).fill(Color.secondary.opacity(0.08))
                            .overlay(VStack(spacing: 8) { ProgressView(); Text("Pitching…").font(.caption).foregroundStyle(.secondary) })
                    }
                }
            } else if let top = pitches.first {
                if showAll || pitches.count == 1 {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(Array(pitches.enumerated()), id: \.element.id) { i, p in card(p, best: i == 0 && pitches.count > 1, waiting: false) }
                    }
                } else {
                    // The winner, ready to confirm; the others are one click away.
                    HStack(alignment: .top, spacing: 20) {
                        card(top, best: true, waiting: false).frame(maxWidth: 460)
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Up against").font(.headline)
                            ForEach(pitches.dropFirst()) { p in
                                HStack(alignment: .firstTextBaseline) {
                                    Text(String(format: "%.1f", p.score.total)).font(.title3.bold().monospacedDigit())
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(p.title).font(.callout).lineLimit(2)
                                        Text(p.modelName).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            Button("See Other Pitches") { withAnimation(Theme.quick) { showAll = true } }
                                .buttonStyle(.soft)
                            Spacer()
                        }
                        .frame(maxWidth: 280, alignment: .leading)
                    }
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func card(_ p: ScriptShootout.Pitch, best: Bool, waiting: Bool) -> some View {
        let on = hovered == p.id
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(p.modelName).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if best { Text("Top score").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 3).background(Capsule().fill(Color.accentColor)) }
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(p.judges > 0 ? String(format: "%.1f", p.score.total) : "–").font(.system(size: 30, weight: .bold).monospacedDigit())
                Text("/ 10").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Text(p.title).font(.system(size: 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            if p.judges > 0 {
                VStack(spacing: 5) {
                    bar("Hook", p.score.hook); bar("Keeps watching", p.score.retention)
                    bar("Clear when heard", p.score.clarity); bar("Accurate", p.score.accuracy)
                }
            }
            Text("“\(p.hook)”").font(.system(size: 12)).italic().foregroundStyle(.secondary).lineLimit(5)
            Text(p.chapters.map(\.title).joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(3)
            if let note = p.notes.first { Text(note).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(3) }
            Spacer(minLength: 0)
            if waiting {
                Text("Waiting for the scores").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            } else {
                Button { choose(p) } label: { Text(best ? "Continue with This" : "Make This One").frame(maxWidth: .infinity) }
                    .buttonStyle(.primaryLarge)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.secondary.opacity(on ? 0.1 : 0.06)))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(best ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.06), lineWidth: best ? 2 : 1))
        .scaleEffect(on ? 1.01 : 1)
        .animation(.spring(duration: 0.25), value: on)
        .onHover { hovered = $0 ? p.id : nil }
    }

    private func bar(_ label: String, _ v: Double) -> some View {
        HStack(spacing: 8) {
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 100, alignment: .leading)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.15))
                    Capsule().fill(Color.accentColor.gradient).frame(width: g.size.width * v / 10)
                }
            }
            .frame(height: 5)
            Text(String(format: "%.0f", v)).font(.system(size: 11).monospacedDigit()).frame(width: 16, alignment: .trailing)
        }
    }
}
