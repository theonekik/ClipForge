import AVFoundation
import ClipForgeCore
import SwiftUI

/// The voices each engine offers, loaded once per engine and kept for the session.
@MainActor @Observable
final class VoiceLibrary {
    private(set) var options: [String: [VoiceOption]] = [:]
    private(set) var loading: Set<String> = []
    private(set) var previewing: String?
    @ObservationIgnored private var player: AVAudioPlayer?

    func load(_ engine: SpeechEngine, force: Bool = false) {
        guard force || options[engine.id] == nil, !loading.contains(engine.id) else { return }
        loading.insert(engine.id)
        Task {
            let list = await SpeechSynthesizer(engine: engine).voiceOptions()
            options[engine.id] = list
            loading.remove(engine.id)
        }
    }

    /// Plays a short line in this voice (made once, then kept in Caches).
    func preview(_ engine: SpeechEngine, voice: String?) {
        let key = "\(engine.id)|\(voice ?? "default")"
        player?.stop()
        if previewing == key { previewing = nil; return }
        previewing = key
        Task {
            defer { if previewing == key && player?.isPlaying != true { previewing = nil } }
            let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("ClipForge/voice-previews")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let safe = key.map { $0.isLetter || $0.isNumber ? $0 : "-" }
            let base = dir.appendingPathComponent(String(safe))
            let existing = ["mp3", "wav", "aiff"].map { base.appendingPathExtension($0) }
                .first { FileManager.default.fileExists(atPath: $0.path) }
            let url: URL
            if let existing { url = existing } else {
                do {
                    url = try await SpeechSynthesizer(engine: engine)
                        .synthesize("Here's how I would sound narrating your next video.", voice: voice, to: base)
                } catch { previewing = nil; return }
            }
            guard previewing == key, let p = try? AVAudioPlayer(contentsOf: url) else { return }
            player = p
            p.play()
            try? await Task.sleep(for: .seconds(p.duration + 0.1))
            if previewing == key { previewing = nil }
        }
    }
}

/// A button showing the chosen voice; opens a searchable list of every
/// ready engine's voices, each with a ▶ to hear it.
struct VoicePicker: View {
    @Bindable var model: AppModel
    @Binding var choice: VoiceChoice
    /// Only this engine's voices (Settings' default voice).
    var engineID: String?
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "waveform").foregroundStyle(.secondary)
                Text(engineID == nil ? choice.label(in: model.settings)
                                     : VoiceOption.displayName(choice.voice ?? "Choose a voice"))
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9)).foregroundStyle(.secondary)
            }
        }
        .help("Choose the narration voice")
        .onAppear { if ProcessInfo.processInfo.environment["CLIPFORGE_SHOW_VOICES"] != nil { open = true } }
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VoiceList(model: model, choice: $choice, engineID: engineID) { open = false }
                .frame(width: 420, height: 480)
        }
    }
}

struct VoiceList: View {
    @Bindable var model: AppModel
    @Binding var choice: VoiceChoice
    var engineID: String?
    var done: () -> Void
    @State private var engine = ""
    @State private var search = ""

    private var engines: [SpeechEngine] {
        model.settings.speechEngines.filter { $0.isReady && $0.kind != .apple && (engineID == nil || $0.id == engineID) }
    }
    private var current: SpeechEngine? { engines.first { $0.id == engine } ?? engines.first }

    var body: some View {
        VStack(spacing: 0) {
            if engines.count > 1 {
                Picker("Provider", selection: $engine) {
                    ForEach(engines) { Text($0.name).tag($0.id) }
                }
                .pickerStyle(.segmented).labelsHidden().padding([.horizontal, .top], 12)
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search \(options.count) voices", text: $search).textFieldStyle(.plain)
                if let current, model.voices.loading.contains(current.id) { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 10).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.secondary.opacity(0.1)))
            .padding(12)
            Divider()
            if let current {
                List {
                    ForEach(groups, id: \.0) { group, items in
                        Section(group) {
                            ForEach(items) { v in row(v, engine: current) }
                        }
                    }
                }
                .listStyle(.inset)
                .overlay {
                    if options.isEmpty, !model.voices.loading.contains(current.id) {
                        if current.isLocal {
                            ContentUnavailableView("\(current.name) isn't running", systemImage: "bolt.horizontal.circle",
                                                   description: Text("It runs on this Mac. Open it, then reload. It must stay open while the voice is recorded."))
                            .overlay(alignment: .bottom) {
                                Button("Reload") { model.voices.load(current, force: true) }.buttonStyle(.soft).padding(.bottom, 40)
                            }
                        } else {
                            ContentUnavailableView("No voices listed", systemImage: "waveform.slash",
                                                   description: Text("\(current.name) didn't return a voice list. Check its key in Settings → Voices."))
                        }
                    }
                }
            } else {
                ContentUnavailableView("No voice provider ready", systemImage: "waveform.slash",
                                       description: Text("Add a key in Settings → Voices."))
            }
        }
        .onAppear {
            engine = engineID ?? (engines.contains { $0.id == choice.engine } ? choice.engine : engines.first?.id ?? "")
            for e in engines { model.voices.load(e) }
        }
    }

    private var options: [VoiceOption] {
        guard let current else { return [] }
        let all = model.voices.options[current.id] ?? []
        guard !search.isEmpty else { return all }
        return all.filter { "\($0.name) \($0.detail) \($0.group) \($0.id)".localizedCaseInsensitiveContains(search) }
    }

    private var groups: [(String, [VoiceOption])] {
        var order: [String] = []; var by: [String: [VoiceOption]] = [:]
        for o in options { if by[o.group] == nil { order.append(o.group) }; by[o.group, default: []].append(o) }
        return order.map { ($0, by[$0]!) }
    }

    private func row(_ v: VoiceOption, engine e: SpeechEngine) -> some View {
        let picked = choice.engine == e.id && (choice.voice ?? e.defaultVoice) == v.id
        let playing = model.voices.previewing == "\(e.id)|\(v.id)"
        return HStack(spacing: 10) {
            Button { model.voices.preview(e, voice: v.id) } label: {
                Image(systemName: playing ? "stop.circle.fill" : "play.circle")
                    .font(.system(size: 18)).foregroundStyle(playing ? Color.accentColor : .secondary)
            }
            .buttonStyle(.plain).help(e.kind == .edge ? "Listen" : "Listen (uses a little of your \(e.name) quota once)")
            VStack(alignment: .leading, spacing: 1) {
                Text(v.name).font(.system(size: 13, weight: picked ? .semibold : .regular))
                if !v.detail.isEmpty { Text(v.detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer()
            if picked { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
        }
        .contentShape(Rectangle())
        .onTapGesture { choice = VoiceChoice(engine: e.id, voice: v.id); done() }
    }
}
