// Spike 2: composite a transparent graphics track over presenter footage,
// keep the presenter's audio, and export to MP4 with AVFoundation only.
//
// usage: swift run spike-overlay <footage.mov> <overlay.mov> [1080|portrait]
import AVFoundation
import ClipForgeCore
import Foundation

let args = CommandLine.arguments
guard args.count >= 3 else {
    print("usage: spike-overlay <footage> <overlay.mov> [1080|portrait]"); exit(2)
}
let footageURL = URL(fileURLWithPath: args[1])
let overlayURL = URL(fileURLWithPath: args[2])
let portrait = args.count > 3 && args[3] == "portrait"
let renderSize = portrait ? CGSize(width: 1080, height: 1920) : CGSize(width: 1920, height: 1080)

Spike.run {
    let footage = AVURLAsset(url: footageURL)
    let overlay = AVURLAsset(url: overlayURL)
    let duration = try await footage.load(.duration)
    let overlayDuration = try await overlay.load(.duration)

    let composition = AVMutableComposition()
    guard let baseSource = try await footage.loadTracks(withMediaType: .video).first,
          let overlaySource = try await overlay.loadTracks(withMediaType: .video).first,
          let baseTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: OverlayCompositor.baseTrackID),
          let overlayTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: OverlayCompositor.overlayTrackID)
    else { throw CocoaError(.fileReadCorruptFile) }

    try baseTrack.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: baseSource, at: .zero)
    // The graphics come in one second after the presenter starts.
    let overlayStart = CMTime(seconds: 1, preferredTimescale: 600)
    let overlayRange = CMTimeRange(start: .zero, duration: min(overlayDuration, duration - overlayStart))
    try overlayTrack.insertTimeRange(overlayRange, of: overlaySource, at: overlayStart)
    if let audio = try await footage.loadTracks(withMediaType: .audio).first,
       let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
        try audioTrack.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: audio, at: .zero)
    }

    let instruction = AVMutableVideoCompositionInstruction()
    instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
    instruction.layerInstructions = [
        AVMutableVideoCompositionLayerInstruction(assetTrack: overlayTrack),
        AVMutableVideoCompositionLayerInstruction(assetTrack: baseTrack),
    ]
    let videoComposition = AVMutableVideoComposition()
    videoComposition.customVideoCompositorClass = OverlayCompositor.self
    videoComposition.renderSize = renderSize
    videoComposition.frameDuration = CMTime(value: 1, timescale: 30)
    videoComposition.instructions = [instruction]

    let out = Spike.out.appendingPathComponent("hybrid-\(portrait ? "portrait" : "1080").mp4")
    try? FileManager.default.removeItem(at: out)
    guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHEVCHighestQuality) else {
        throw CocoaError(.featureUnsupported)
    }
    session.videoComposition = videoComposition

    let start = Date()
    var peak = MemoryProbe.footprintMB()
    let sampler = Task { @MainActor in
        while !Task.isCancelled {
            peak = max(peak, MemoryProbe.footprintMB())
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
    try await session.export(to: out, as: .mp4)
    sampler.cancel()
    let elapsed = Date().timeIntervalSince(start)
    Spike.log(String(format: "exported %.1f s of video in %.1f s (%.1fx realtime), peak app memory %.0f MB",
                     duration.seconds, elapsed, duration.seconds / elapsed, peak))
    Spike.log("wrote \(out.path)")
}
