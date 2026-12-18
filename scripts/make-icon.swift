import AppKit
import CoreGraphics
let src = NSImage(contentsOfFile: CommandLine.arguments[1])!
var r = CGRect(origin: .zero, size: src.size)
let full = src.cgImage(forProposedRect: &r, context: nil, hints: nil)!
// Artwork only (clapper, screen, ring, sparkle), no text. Image coords are top-left origin for cropping.
let crop = full.cropping(to: CGRect(x: 165, y: 140, width: 920, height: 690))!
let S = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: S, height: S, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
// Background: deep violet glow, top-left, into near-black indigo.
let g = CGGradient(colorsSpace: cs, colors: [CGColor(red: 0.22, green: 0.08, blue: 0.36, alpha: 1), CGColor(red: 0.07, green: 0.03, blue: 0.19, alpha: 1), CGColor(red: 0.04, green: 0.02, blue: 0.13, alpha: 1)] as CFArray, locations: [0, 0.55, 1])!
ctx.drawRadialGradient(g, startCenter: CGPoint(x: 300, y: 760), startRadius: 0, endCenter: CGPoint(x: 512, y: 512), endRadius: 820, options: [.drawsAfterEndLocation])
// Soft elliptical mask so the artwork's own background melts into ours.
let w = 880.0, h = w * 690 / 920
let dst = CGRect(x: (Double(S) - w) / 2, y: (Double(S) - h) / 2 + 10, width: w, height: h)
let gray = CGColorSpaceCreateDeviceGray()
let m = CGContext(data: nil, width: S, height: S, bitsPerComponent: 8, bytesPerRow: 0, space: gray, bitmapInfo: 0)!
m.saveGState()
m.translateBy(x: dst.midX, y: dst.midY); m.scaleBy(x: 1, y: h / w)
let mg = CGGradient(colorsSpace: gray, colors: [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 1), CGColor(gray: 0, alpha: 1)] as CFArray, locations: [0, 0.86, 1])!
m.drawRadialGradient(mg, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: w / 2 * 1.12, options: [])
m.restoreGState()
ctx.saveGState(); ctx.clip(to: CGRect(x: 0, y: 0, width: S, height: S), mask: m.makeImage()!)
ctx.draw(crop, in: dst); ctx.restoreGState()
let out = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! out.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
