import AppKit
import QuickLookThumbnailing

enum FilePreviewThumbnail {
    private static let cache = ThumbnailCache(
        rowBytes: 8 * 1024 * 1024, previewBytes: 32 * 1024 * 1024)

    /// Cache-only, never touching disk, so a warm tile renders on the same frame.
    static func cached(_ url: URL, maxPixel: CGFloat) -> NSImage? {
        cache.cached(url, maxPixel: maxPixel)
    }

    static func purgePreviews() {
        cache.purgePreviews()
    }

    static func purgeRows() {
        cache.purgeRows()
    }

    /// Returns the render directly, so an eviction mid-flight can't strand a placeholder.
    static func loadAsync(_ url: URL, maxPixel: CGFloat) async -> NSImage? {
        if let cached = cached(url, maxPixel: maxPixel) { return cached }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: maxPixel, height: maxPixel), scale: 2,
            representationTypes: .all)
        let rendered = try? await QLThumbnailGenerator.shared.generateBestRepresentation(
            for: request)
        guard let rendered = rendered?.cgImage else { return nil }
        let cgImage = fitting(rendered, within: Int(request.size.width * request.scale))
        let image = NSImage(
            cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        cache.store(
            image, for: url, maxPixel: maxPixel, cost: cgImage.bytesPerRow * cgImage.height)
        return image
    }

    /// A type icon comes back at twice the asked size and often 16-bit: 512 KB for a 64 KB tile.
    static func fitting(_ image: CGImage, within pixels: Int) -> CGImage {
        let longest = max(image.width, image.height)
        guard longest > pixels, let space = CGColorSpace(name: CGColorSpace.displayP3) else {
            return image
        }
        let scale = CGFloat(pixels) / CGFloat(longest)
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }
}
