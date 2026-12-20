import AppKit
import ImageIO
import SwiftUI

/// Small, decoded-once pictures for cards. Big posters are scaled down while
/// they're read (never decoded at full size), and the cache drops old ones
/// on its own when memory is short.
@MainActor
enum Thumbnails {
    private static let cache: NSCache<NSURL, NSImage> = {
        let c = NSCache<NSURL, NSImage>()
        c.countLimit = 300
        c.totalCostLimit = 120 * 1024 * 1024
        return c
    }()

    /// Keyed by path and modification time, so a remade file shows its new picture.
    private static func key(_ url: URL, maxPixels: Int) -> NSURL {
        let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0
        return NSURL(string: url.absoluteString + "#\(Int(date))-\(maxPixels)") ?? url as NSURL
    }

    static func cached(_ url: URL, maxPixels: Int = 640) -> NSImage? { cache.object(forKey: key(url, maxPixels: maxPixels)) }

    static func load(_ url: URL, maxPixels: Int = 640) async -> NSImage? {
        if let hit = cached(url, maxPixels: maxPixels) { return hit }
        let image = await Task.detached(priority: .utility) { () -> CGImage? in
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                         kCGImageSourceCreateThumbnailWithTransform: true,
                                         kCGImageSourceShouldCacheImmediately: true,
                                         kCGImageSourceThumbnailMaxPixelSize: maxPixels]
            return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
        }.value
        guard let image else { return nil }
        let ns = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        cache.setObject(ns, forKey: key(url, maxPixels: maxPixels), cost: image.bytesPerRow * image.height)
        return ns
    }
}

/// A poster loaded through `Thumbnails`, with a placeholder until it's in.
struct PosterImage: View {
    let url: URL?
    var symbol = "paintpalette"
    var maxPixels = 640
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: symbol).font(.system(size: 26)).foregroundStyle(.tertiary)
            }
        }
        .task(id: url) {
            guard let url else { image = nil; return }
            image = Thumbnails.cached(url, maxPixels: maxPixels)
            if image == nil { image = await Thumbnails.load(url, maxPixels: maxPixels) }
        }
    }
}
