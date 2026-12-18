import AppKit
// Header logo: the icon's artwork alone on a transparent background, edges faded.
let src = NSImage(contentsOfFile: CommandLine.arguments[1])!
var r = CGRect(origin: .zero, size: src.size)
let full = src.cgImage(forProposedRect: &r, context: nil, hints: nil)!
let crop = full.cropping(to: CGRect(x: 165, y: 140, width: 920, height: 690))!
let W = 920, H = 690
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
// Alpha from brightness: the dark background drops out, the glowing artwork stays.
let rep = NSBitmapImageRep(cgImage: crop)
let gray = CGColorSpaceCreateDeviceGray()
let m = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W, space: gray, bitmapInfo: 0)!
let buf = m.data!.assumingMemoryBound(to: UInt8.self)
for y in 0..<H { for x in 0..<W {
    let c = rep.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
    let v = max(c.redComponent, c.greenComponent, c.blueComponent)
    let a = min(1, max(0, (v - 0.22) / 0.25))
    buf[y * W + x] = UInt8(a * 255)
}}
ctx.clip(to: CGRect(x: 0, y: 0, width: W, height: H), mask: m.makeImage()!)
ctx.draw(crop, in: CGRect(x: 0, y: 0, width: W, height: H))
try! NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
