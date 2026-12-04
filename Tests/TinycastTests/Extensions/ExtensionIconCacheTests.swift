import AppKit
import Testing

@testable import Tinycast

/// Serialized because `ExtensionIconCache`'s caches are the process's own.
@Suite(.serialized)
struct ExtensionIconCacheTests {
    private let scratch: ScratchDirectory

    init() throws {
        scratch = try ScratchDirectory("extension-icon-cache")
    }

    private func writePNG(_ name: String) throws -> URL {
        let url = scratch.url.appending(path: name)
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
        try #require(rep.representation(using: .png, properties: [:])).write(to: url)
        return url
    }

    /// The file is gone, so only a cache hit can still answer.
    @Test func purgingImagesDropsFullSizeImagesButKeepsFetchedIcons() async throws {
        let iconURL = try writePNG("icon.png")
        let imageURL = try writePNG("image.png")
        let originalURL = try writePNG("original.png")
        #expect(await ExtensionIconCache.loadRemoteAsync(iconURL) != nil)
        #expect(await ExtensionIconCache.loadRemoteAsync(imageURL, asIcon: false) != nil)
        #expect(await ExtensionIconCache.loadOriginalAsync(atPath: originalURL.path) != nil)
        for url in [iconURL, imageURL, originalURL] { try FileManager.default.removeItem(at: url) }

        #expect(await ExtensionIconCache.loadRemoteAsync(imageURL, asIcon: false) != nil)
        ExtensionIconCache.purgeImages()

        #expect(await ExtensionIconCache.loadRemoteAsync(iconURL) != nil)
        #expect(await ExtensionIconCache.loadRemoteAsync(imageURL, asIcon: false) == nil)
        #expect(await ExtensionIconCache.loadOriginalAsync(atPath: originalURL.path) == nil)
    }
}
