import AVFoundation
import CryptoKit
import Foundation

/// Renders a project to MP4: each scene is rendered once to a cached clip
/// (keyed by everything that affects its pixels), then the clips and the
/// narration are laid end to end and encoded.
@MainActor
public final class ExportPipeline {
    /// Narration starts this long after its scene begins, and the scene holds
    /// this long after the narration ends.
    public static let narrationLead = 0.4
    public static let narrationTail = 0.6

    public struct Progress: Sendable {
        public var fraction: Double
        public var message: String
        public init(fraction: Double, message: String) { self.fraction = fraction; self.message = message }
    }

    private let package: ProjectPackage
    private let catalog: TemplateCatalog
    private var renderer: TemplateRenderer?

    public init(package: ProjectPackage, catalog: TemplateCatalog) {
        self.package = package; self.catalog = catalog
    }

    /// Seconds a scene stays on screen.
    public static func duration(of scene: VideoScene, templateDuration: Double) -> Double {
        var d = max(templateDuration, scene.minDuration ?? 0)
        if let n = scene.narration { d = max(d, narrationLead + n.duration + narrationTail) }
        return d
    }

    @discardableResult
    public func export(_ project: Project, to output: URL? = nil,
                       progress: @escaping @MainActor (Progress) -> Void = { _ in }) async throws -> URL {
        try package.ensureFolders()
        let format = project.format
        let renderer = self.renderer ?? TemplateRenderer(format: format)
        self.renderer = renderer
        renderer.resize(to: format)

        var clips: [(url: URL, duration: Double, narration: Narration?)] = []
        for (i, scene) in project.scenes.enumerated() {
            try Task.checkCancellation()
            let manifest = catalog.manifest(scene.template)
            let params = project.effectiveParams(for: scene, manifest: manifest)
            let label = "VideoScene \(i + 1) of \(project.scenes.count)"
            let clip = try await renderScene(scene, params: params, format: format, renderer: renderer) { f in
                progress(Progress(fraction: (Double(i) + f) / Double(project.scenes.count) * 0.85,
                                  message: "Rendering \(label)"))
            }
            clips.append((clip.url, clip.duration, scene.narration))
        }

        progress(Progress(fraction: 0.87, message: "Assembling"))
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let audio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw CocoaError(.featureUnsupported) }
        var cursor = CMTime.zero
        for clip in clips {
            let asset = AVURLAsset(url: clip.url)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { continue }
            let clipDuration = try await asset.load(.duration)
            try video.insertTimeRange(CMTimeRange(start: .zero, duration: clipDuration), of: track, at: cursor)
            if let n = clip.narration {
                let vo = AVURLAsset(url: package.media.appendingPathComponent(n.file))
                if let voTrack = try await vo.loadTracks(withMediaType: .audio).first {
                    let voDuration = try await vo.load(.duration)
                    let at = cursor + CMTime(seconds: Self.narrationLead, preferredTimescale: 600)
                    try audio.insertTimeRange(CMTimeRange(start: .zero, duration: voDuration), of: voTrack, at: at)
                }
            }
            cursor = cursor + clipDuration
        }
        if audio.segments.isEmpty { composition.removeTrack(audio) }

        let safeTitle = project.title.replacingOccurrences(of: "[^A-Za-z0-9 _-]", with: "", options: .regularExpression)
        let out = output ?? package.exports.appendingPathComponent("\(safeTitle.isEmpty ? "export" : safeTitle) \(project.aspect.shortLabel.replacingOccurrences(of: ":", with: "x")).mp4")
        try? FileManager.default.removeItem(at: out)
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw CocoaError(.featureUnsupported)
        }
        progress(Progress(fraction: 0.9, message: "Encoding MP4"))
        try await session.export(to: out, as: .mp4)
        progress(Progress(fraction: 1, message: "Exported"))
        return out
    }

    /// Renders (or reuses) one scene's clip.
    public func renderScene(_ scene: VideoScene, params: [String: JSONValue], format: RenderFormat,
                            renderer: TemplateRenderer,
                            progress: @MainActor (Double) -> Void) async throws -> (url: URL, duration: Double) {
        let templateDuration = try await renderer.load(
            template: catalog.entry(scene.template), root: catalog.root,
            params: params.mapValues(\.foundation), transparent: false)
        let duration = Self.duration(of: scene, templateDuration: templateDuration)
        let frames = Int((duration * Double(format.fps)).rounded(.up))

        let enc = JSONEncoder(); enc.outputFormatting = .sortedKeys
        var hasher = SHA256()
        hasher.update(data: catalog.sourceData(scene.template))
        hasher.update(data: try enc.encode(params))
        hasher.update(data: Data("\(format.width)x\(format.height)@\(format.fps)#\(frames)".utf8))
        let key = hasher.finalize().prefix(12).map { String(format: "%02x", $0) }.joined()
        let url = package.sceneCache.appendingPathComponent("\(scene.template)-\(key).mp4")
        if FileManager.default.fileExists(atPath: url.path) { progress(1); return (url, duration) }

        let partial = url.appendingPathExtension("partial")
        let writer = try MovieWriter(url: partial, format: format, codec: .hevc)
        for i in 0..<frames {
            try Task.checkCancellation()
            try await writer.append(try await renderer.frame(at: Double(i) / Double(format.fps)))
            if i % 15 == 0 { progress(Double(i) / Double(frames)) }
        }
        try await writer.finish()
        try FileManager.default.moveItem(at: partial, to: url)
        progress(1)
        return (url, duration)
    }

    /// Deletes cached clips not used by the current project at its current format.
    public static func clearCache(_ package: ProjectPackage) {
        try? FileManager.default.removeItem(at: package.sceneCache)
        try? package.ensureFolders()
    }
}
