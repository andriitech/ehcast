import AppKit
import Testing

@testable import Tinycast

struct ThumbnailCacheTests {
    private let row = URL(filePath: "/tmp/row.png")
    private let preview = URL(filePath: "/tmp/preview.png")

    private func filled() -> ThumbnailCache {
        let cache = ThumbnailCache(rowBytes: 1024 * 1024, previewBytes: 1024 * 1024)
        cache.store(NSImage(size: NSSize(width: 64, height: 64)), for: row, maxPixel: 64, cost: 16_384)
        cache.store(
            NSImage(size: NSSize(width: 900, height: 900)), for: preview, maxPixel: 900, cost: 16_384)
        return cache
    }

    @Test func purgingPreviewsKeepsRowTiles() {
        let cache = filled()
        cache.purgePreviews()
        #expect(cache.cached(row, maxPixel: 64) != nil)
        #expect(cache.cached(preview, maxPixel: 900) == nil)
    }

    @Test func purgingRowsKeepsPreviews() {
        let cache = filled()
        cache.purgeRows()
        #expect(cache.cached(row, maxPixel: 64) == nil)
        #expect(cache.cached(preview, maxPixel: 900) != nil)
    }
}
