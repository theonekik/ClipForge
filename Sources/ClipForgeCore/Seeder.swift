import Foundation

/// A shareable build carries styles, built looks and style previews in
/// `Contents/Resources/Seed`. On launch, anything missing from Application
/// Support is copied in once, so a new Mac starts with every style ready.
public enum Seeder {
    public static func run(bundleResources: URL?, into supportRoot: URL? = nil) {
        guard let seed = bundleResources?.appendingPathComponent("Seed"),
              FileManager.default.fileExists(atPath: seed.path) else { return }
        let fm = FileManager.default
        let support = supportRoot ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ClipForge")
        let marker = support.appendingPathComponent(".seeded")
        // Seed once per build, so styles the user later removes stay removed.
        let build = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "0"
        if (try? String(contentsOf: marker, encoding: .utf8)) == build { return }
        // Studio/sources/<repo>, Studio/posters/<file>, Looks/<look>: copy each that's missing.
        for group in ["Studio/sources", "Studio/posters", "Looks"] {
            let from = seed.appendingPathComponent(group), to = support.appendingPathComponent(group)
            try? fm.createDirectory(at: to, withIntermediateDirectories: true)
            for item in (try? fm.contentsOfDirectory(atPath: from.path)) ?? [] where !item.hasPrefix(".") {
                let dest = to.appendingPathComponent(item)
                if !fm.fileExists(atPath: dest.path) { try? fm.copyItem(at: from.appendingPathComponent(item), to: dest) }
            }
        }
        try? build.write(to: marker, atomically: true, encoding: .utf8)
    }
}

/// The free Edge voice needs the small `edge-tts` tool. This installs it with
/// the Mac's own Python (macOS offers the Command Line Tools if they're missing).
public enum EdgeVoiceSetup {
    public static var isInstalled: Bool { Tool.find("edge-tts") != nil }

    public static func install() async throws {
        let python = "/usr/bin/python3"
        // Without the Command Line Tools this shows Apple's installer and fails; try again after it finishes.
        do { try await Tool.run(python, ["-m", "pip", "install", "--user", "--upgrade", "--quiet", "edge-tts"]) }
        catch {
            throw NarrationError.failed("Couldn't install the free voice. If macOS offered to install developer tools, let it finish and try again. (\(error))")
        }
        guard isInstalled else { throw NarrationError.failed("The free voice installed but ClipForge can't find it.") }
    }
}
