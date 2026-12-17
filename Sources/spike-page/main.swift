// Faceless spike F0: can the renderer play pages written to other contracts
// (Lemo-Opuscar's render(t)/READY/DUR), three.js/WebGL and Canvas 2D, at both
// output shapes, fast enough and within memory?
//
// usage: spike-page <page.html> <served-root> [WxH] [from] [to] [query]
import ClipForgeCore
import Foundation

let a = CommandLine.arguments
guard a.count >= 3 else { print("usage: spike-page <page.html> <root> [WxH] [from] [to] [query]"); exit(2) }
let page = URL(fileURLWithPath: a[1]), root = URL(fileURLWithPath: a[2])
let size = (a.count > 3 ? a[3] : "1920x1080").split(separator: "x").compactMap { Int($0) }
let format = RenderFormat(width: size[0], height: size[1], fps: 30)
let from = a.count > 4 ? Double(a[4]) ?? 0 : 0
let to = a.count > 5 ? Double(a[5]) : nil
let query = a.count > 6 ? a[6] : nil
let name = page.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent + "-\(format.width)x\(format.height)"

Spike.run {
    let before = MemoryProbe.webKitPIDs()
    let renderer = TemplateRenderer(format: format)
    let t0 = Date()
    let duration = try await renderer.load(page: page, servedFrom: root, query: query)
    let ours = MemoryProbe.webKitPIDs().subtracting(before)
    Spike.log(String(format: "%@ · %dx%d · DUR %.2f s · ready in %.1f s", name, format.width, format.height,
                     duration, Date().timeIntervalSince(t0)))
    let events = try await renderer.events()
    Spike.log("events: \(events.count)")

    let end = min(to ?? duration, duration)
    let probe = from + (end - from) * 0.5
    let x = Spike.pixels(try await renderer.frame(at: probe))
    _ = try await renderer.frame(at: from)
    let y = Spike.pixels(try await renderer.frame(at: probe))
    Spike.log("deterministic re-seek: \(x == y ? "identical" : "DIFFERENT")")

    let movie = Spike.out.appendingPathComponent("page-\(name).mp4")
    let writer = try MovieWriter(url: movie, format: format, codec: .hevc)
    let frames = Int(((end - from) * Double(format.fps)).rounded(.up))
    let stills = Set([0.1, 0.5, 0.9].map { Int(Double(frames - 1) * $0) })
    var peakApp = MemoryProbe.footprintMB(), peakWK = MemoryProbe.residentMB(of: ours)
    let start = Date()
    for i in 0..<frames {
        let image = try await renderer.frame(at: from + Double(i) / Double(format.fps))
        try await writer.append(image)
        if stills.contains(i) { Spike.writePNG(image, to: Spike.out.appendingPathComponent("page-\(name)-f\(i).png")) }
        if i % 30 == 0 { peakApp = max(peakApp, MemoryProbe.footprintMB()); peakWK = max(peakWK, MemoryProbe.residentMB(of: ours)) }
    }
    try await writer.finish()
    let took = Date().timeIntervalSince(start)
    Spike.log(String(format: "rendered %d frames (%.1f s of film) in %.1f s → %.1f fps, %.2fx realtime",
                     frames, end - from, took, Double(frames) / took, (end - from) / took))
    Spike.log(String(format: "peak memory: app %.0f MB, WebKit %.0f MB", peakApp, peakWK))
    Spike.log("wrote \(movie.path)")
}
