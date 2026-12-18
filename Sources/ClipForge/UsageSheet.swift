import ClipForgeCore
import SwiftUI

/// The AI calls made for the open video: each step's calls, tokens and time.
struct UsageSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var totals: [UsageLog.Total] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("AI usage").font(.title2.weight(.semibold))
                Text(model.project.title).foregroundStyle(.secondary)
            }
            if totals.isEmpty {
                Text("No AI calls recorded for this video yet. Calls are counted from this version of ClipForge on.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 80)
            } else {
                HStack(spacing: 12) {
                    stat("\(totals.map(\.calls).reduce(0, +))", "calls")
                    stat(UsageLog.fmt(totals.map(\.tokens).reduce(0, +)), "tokens")
                    stat(Self.time(totals.map(\.seconds).reduce(0, +)), "waiting on models")
                }
                let maxTokens = max(1, totals.map(\.tokens).max() ?? 1)
                VStack(spacing: 10) {
                    ForEach(totals) { t in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(t.step).font(.system(size: 13, weight: .medium))
                                Spacer()
                                Text("\(t.calls) call\(t.calls == 1 ? "" : "s") · \(UsageLog.fmt(t.tokens)) tokens · \(Self.time(t.seconds))")
                                    .font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
                            }
                            GeometryReader { g in
                                Capsule().fill(Color.accentColor.gradient)
                                    .frame(width: max(4, g.size.width * CGFloat(t.tokens) / CGFloat(maxTokens)))
                            }
                            .frame(height: 6)
                            Text(t.models.sorted().joined(separator: ", ") + (t.failed > 0 ? " · \(t.failed) failed" : "")
                                 + (t.costUSD > 0 ? String(format: " · $%.2f at list price", t.costUSD) : ""))
                                .font(.system(size: 11)).foregroundStyle(.tertiary)
                        }
                    }
                }
                Text("Voice, drawing, captions and encoding run on your Mac and use no AI tokens.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(24)
        .frame(width: 520)
        .task {
            if let url = model.package?.url { totals = UsageLog.totals(UsageLog.entries(project: url)) }
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 22, weight: .semibold).monospacedDigit())
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.5)))
    }

    static func time(_ s: Double) -> String { s < 90 ? "\(Int(s.rounded())) s" : String(format: "%.1f min", s / 60) }
}
