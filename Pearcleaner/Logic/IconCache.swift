//
//  IconCache.swift
//  Pearcleaner
//

import AppKit

/// Shared downscaled icon cache. NSWorkspace icon lookup is expensive and the
/// full-size images waste memory, so each icon is rasterised once at the point
/// size the UI asks for and reused. Callers include background scan workers,
/// so scaling goes through Core Graphics: no `lockFocus` (main-thread only),
/// no drawing handler closure (which would pin the full-size source per
/// entry), and no swap of `NSGraphicsContext.current` (global state).
final class IconCache {
    static let shared = IconCache()

    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 500
    }

    /// File/folder icon for `path`, rasterised at `size` points. NSWorkspace
    /// always returns an image for a path, so this is never nil.
    func icon(forPath path: String, size: CGFloat = 32) -> NSImage {
        let key = "\(path)|\(size)" as NSString
        if let cached = cache.object(forKey: key) { return cached }

        let source = NSWorkspace.shared.icon(forFile: path)
        let scaled = IconCache.scaled(source, to: size) ?? source
        cache.setObject(scaled, forKey: key)
        return scaled
    }

    private static func scaled(_ image: NSImage, to size: CGFloat) -> NSImage? {
        var rect = NSRect(origin: .zero, size: image.size)
        guard let source = image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        else { return nil }

        // Rasterise at the display scale so the downscaled icon stays sharp.
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let side = Int((size * scale).rounded())
        guard side > 0,
            let context = CGContext(
                data: nil,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { return nil }

        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let downscaled = context.makeImage() else { return nil }

        return NSImage(cgImage: downscaled, size: NSSize(width: size, height: size))
    }
}
