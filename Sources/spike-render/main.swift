// Spike 1: can one off-screen WKWebView render a template frame by frame,
// deterministically, fast enough, and within the memory budget?
//
// usage: swift run spike-render [template] [1080|portrait|4k] [h264|hevc|prores]
import ClipForgeCore
import Foundation

let args = CommandLine.arguments
let templateName = args.count > 1 ? args[1] : "diagram-reveal"
let formatName = args.count > 2 ? args[2] : "1080"
let codecName = args.count > 3 ? args[3] : "hevc"

let format: RenderFormat = switch formatName {
case "portrait": .portrait1080
case "4k": .landscape4K
default: .landscape1080
}
let codec: MovieWriter.Codec = switch codecName {
case "h264": .h264
case "prores": .proRes4444
default: .hevc
}

Spike.run {
    let webKitBefore = MemoryProbe.webKitPIDs()
    let renderer = TemplateRenderer(format: format)
    let duration = try await renderer.load(template: Spike.template(templateName), root: Spike.templates,
                                           params: [:], transparent: codec == .proRes4444)
    let ourWebKit = MemoryProbe.webKitPIDs().subtracting(webKitBefore)
    let frames = Int((duration * Double(format.fps)).rounded(.up))
    Spike.log("template \(templateName) · \(format.width)x\(format.height)@\(format.fps) · \(codecName) · \(String(format: "%.2f", duration)) s · \(frames) frames")

    // Determinism: the same t twice, with other frames in between, must match.
    let probeT = duration * 0.6
    let a = Spike.pixels(try await renderer.frame(at: probeT))
    _ = try await renderer.frame(at: 0.1)
    let b = Spike.pixels(try await renderer.frame(at: probeT))
    Spike.log("deterministic re-seek: \(a == b ? "identical" : "DIFFERENT") (\(a.count) bytes)")

    let ext = codec == .proRes4444 ? "mov" : "mp4"
    let movie = Spike.out.appendingPathComponent("\(templateName)-\(formatName)-\(codecName).\(ext)")
    let writer = try MovieWriter(url: movie, format: format, codec: codec)
    let stillTimes = Set([0.15, 0.4, 0.65, 0.95].map { Int(Double(frames - 1) * $0) })
    var peakSelf = MemoryProbe.footprintMB(), peakWebKit = MemoryProbe.residentMB(of: ourWebKit)
    var seekSnapshot = 0.0, encode = 0.0
    let start = Date()

    for i in 0..<frames {
        let t0 = Date()
        let image = try await renderer.frame(at: Double(i) / Double(format.fps))
        let t1 = Date()
        try await writer.append(image)
        seekSnapshot += t1.timeIntervalSince(t0); encode += Date().timeIntervalSince(t1)
        if stillTimes.contains(i) {
            Spike.writePNG(image, to: Spike.out.appendingPathComponent("\(templateName)-\(formatName)-f\(i).png"))
        }
        if i % 30 == 0 {
            peakSelf = max(peakSelf, MemoryProbe.footprintMB())
            peakWebKit = max(peakWebKit, MemoryProbe.residentMB(of: ourWebKit))
        }
    }
    try await writer.finish()
    let total = Date().timeIntervalSince(start)
    Spike.log(String(format: "rendered %d frames in %.1f s → %.1f fps (%.1fx realtime)", frames, total,
                     Double(frames) / total, duration / total))
    Spike.log(String(format: "per frame: seek+snapshot %.1f ms, draw+encode %.1f ms",
                     seekSnapshot / Double(frames) * 1000, encode / Double(frames) * 1000))
    Spike.log(String(format: "peak memory: app %.0f MB, WebKit helpers %.0f MB (%d processes)",
                     peakSelf, peakWebKit, ourWebKit.count))
    Spike.log("wrote \(movie.path)")
}
