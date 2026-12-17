import AppKit
import ClipForgeCore
import SwiftUI

/// Settings for the selected scene, its narration, and the project's look.
struct Inspector: View {
    @Bindable var model: AppModel

    var body: some View {
        Form {
            if let i = model.selectedIndex, let catalog = model.catalog {
                sceneSection(i, catalog: catalog)
                narrationSection(i)
                if let review = model.reviews[model.project.scenes[i].id] { reviewSection(review) }
            }
            projectSection
        }
        .formStyle(.grouped)
        // A fresh form per scene: reused pickers can write the previous
        // scene's value into the newly selected one.
        .id(model.selection)
    }

    // MARK: Scene

    @ViewBuilder
    private func sceneSection(_ i: Int, catalog: TemplateCatalog) -> some View {
        let scene = model.project.scenes[i]
        let manifest = catalog.manifest(scene.template)
        Section {
            Picker("Template", selection: model.binding(scene.id, \.template, default: scene.template)) {
                ForEach(catalog.sceneManifests) { Text($0.name).tag($0.id) }
            }
            if let manifest {
                ForEach(manifest.fields) { field in
                    FieldEditor(field: field, value: paramBinding(scene.id, field, defaults: manifest.defaults))
                }
            }
        } header: {
            Text("Scene \(i + 1)")
        } footer: {
            if let manifest { Text(manifest.summary).foregroundStyle(.secondary) }
        }
    }

    private func paramBinding(_ id: VideoScene.ID, _ field: TemplateManifest.Field,
                              defaults: [String: JSONValue]) -> Binding<JSONValue> {
        let params = model.binding(id, \.params, default: [:])
        return Binding(
            get: { params.wrappedValue[field.key] ?? defaults[field.key] ?? .null },
            set: { params.wrappedValue[field.key] = $0 }
        )
    }

    // MARK: Narration

    @ViewBuilder
    private func narrationSection(_ i: Int) -> some View {
        let scene = model.project.scenes[i]
        let current = scene.narrationIsCurrent(voice: model.project.voice)
        let words = scene.script.split { $0.isWhitespace }.count
        Section {
            TextEditor(text: model.binding(scene.id, \.script, default: ""))
                .font(.body)
                .frame(minHeight: 90)
                .scrollContentBackground(.hidden)
            HStack {
                if model.narrating.contains(scene.id) {
                    ProgressView().controlSize(.small)
                    Text("Generating…").foregroundStyle(.secondary)
                } else if let n = scene.narration, current {
                    Label(String(format: "%.1f s · %@", n.duration, (n.spokenBy ?? n.voice).label(in: model.settings)),
                          systemImage: n.usedFallback ? "arrow.triangle.branch" : "checkmark.circle")
                        .foregroundStyle(n.usedFallback ? Color.orange : Color.secondary)
                        .help(n.fallbackReason.map { "Fallback used. \($0)" } ?? "")
                } else if words > 0 {
                    Label(scene.narration == nil ? "Not generated" : "Script or voice changed",
                          systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                }
                Spacer()
                Button("Generate") { Task { await model.narrate(scene.id) } }
                    .disabled(words == 0 || model.narrating.contains(scene.id) || (current && scene.narration != nil))
            }
            .font(.callout)
        } header: {
            Text("Narration")
        } footer: {
            // The explainer skill's pacing: about 2.3 spoken words a second.
            Text(words > 0 ? String(format: "%d words ≈ %.1f s at 140 words a minute", words, Double(words) / 2.3) : "The scene runs at least as long as its narration.")
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Review

    private func reviewSection(_ review: FrameReviewer.SceneReview) -> some View {
        Section {
            Text(review.summary).foregroundStyle(.secondary)
            ForEach(review.issues, id: \.self) { issue in
                VStack(alignment: .leading, spacing: 3) {
                    Label(issue.problem, systemImage: issue.severity == "high" ? "exclamationmark.octagon" : "exclamationmark.triangle")
                        .foregroundStyle(issue.severity == "low" ? Color.secondary : Color.orange)
                    if !issue.fix.isEmpty { Text(issue.fix).font(.callout).foregroundStyle(.secondary) }
                }
            }
        } header: {
            Text(review.ok ? "Vision review · passed" : "Vision review · \(review.issues.count) issue\(review.issues.count == 1 ? "" : "s")")
        } footer: {
            Text("\(model.settings.model(for: .vision)?.name ?? "Vision model") · \(String(format: "%.1f s", review.seconds))")
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Project

    private var projectSection: some View {
        Section("Project") {
            TextField("Title", text: $model.project.title)
            ColorField(label: "Background", hex: $model.project.style.background)
            ColorField(label: "Text", hex: $model.project.style.ink)
            ColorField(label: "Accent", hex: $model.project.style.accent)
            ColorField(label: "Lines", hex: $model.project.style.muted)
            Picker("Frame rate", selection: $model.project.fps) {
                Text("24 fps").tag(24); Text("30 fps").tag(30); Text("60 fps").tag(60)
            }
        }
    }
}

/// One template field, edited according to its kind.
struct FieldEditor: View {
    let field: TemplateManifest.Field
    @Binding var value: JSONValue

    var body: some View {
        switch field.kind {
        case .text:
            TextField(field.label, text: text, prompt: Text(field.help ?? ""))
        case .longText:
            LabeledContent(field.label) {
                TextField("", text: text, prompt: Text(field.help ?? ""), axis: .vertical).lineLimit(2...4)
            }
        case .lines:
            VStack(alignment: .leading, spacing: 4) {
                Text(field.label)
                TextEditor(text: lines).frame(minHeight: 80).font(.body).scrollContentBackground(.hidden)
                if let help = field.help { Text(help).font(.caption).foregroundStyle(.secondary) }
            }
        case .number:
            TextField(field.label, value: number, format: .number)
        }
    }

    private var text: Binding<String> {
        Binding(get: { value.string ?? "" }, set: { value = .string($0) })
    }
    private var lines: Binding<String> {
        Binding(get: { (value.lines ?? []).joined(separator: "\n") },
                set: { value = .array($0.components(separatedBy: "\n").map { .string($0) }) })
    }
    private var number: Binding<Double> {
        Binding(get: { value.number ?? 0 }, set: { value = .number($0) })
    }
}

/// A colour well bound to a #RRGGBB string.
struct ColorField: View {
    let label: String
    @Binding var hex: String

    var body: some View {
        ColorPicker(selection: Binding(get: { Color(hex: hex) }, set: { hex = $0.hexString }), supportsOpacity: false) {
            HStack {
                Text(label)
                Spacer()
                Text(hex.uppercased()).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
        }
    }
}

extension Color {
    init(hex: String) {
        let v = Int(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0
        self.init(.sRGB, red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255,
                  blue: Double(v & 255) / 255)
    }

    var hexString: String {
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return "#000000" }
        return String(format: "#%02X%02X%02X", Int((c.redComponent * 255).rounded()),
                      Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }
}
