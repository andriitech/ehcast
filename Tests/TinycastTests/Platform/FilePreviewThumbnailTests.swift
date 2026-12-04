import AppKit
import Testing

@testable import Tinycast

/// Serialized because `FilePreviewThumbnail`'s caches are the process's own.
@Suite(.serialized)
struct FilePreviewThumbnailTests {
    nonisolated private static let calculator = URL(filePath: "/System/Applications/Calculator.app")

    private static func bitmap(width: Int, height: Int, bitsPerComponent: Int) throws -> CGImage {
        let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: bitsPerComponent,
                bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    | (bitsPerComponent == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0)))
        context.setFillColor(NSColor.systemTeal.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    @Test func anOversizedSixteenBitIconShrinksToTheBoxAtEightBits() throws {
        let icon = try Self.bitmap(width: 256, height: 256, bitsPerComponent: 16)
        let fitted = FilePreviewThumbnail.fitting(icon, within: 128)
        #expect(fitted.width == 128 && fitted.height == 128)
        #expect(fitted.bitsPerComponent == 8)
        #expect(fitted.bytesPerRow * fitted.height <= 128 * 128 * 4)
    }

    @Test func fittingKeepsTheAspectRatio() throws {
        let wide = try Self.bitmap(width: 400, height: 200, bitsPerComponent: 8)
        let fitted = FilePreviewThumbnail.fitting(wide, within: 128)
        #expect(fitted.width == 128 && fitted.height == 64)
    }

    @Test(arguments: [(128, 128), (100, 40)])
    func aBitmapWithinTheBoxIsLeftAlone(width: Int, height: Int) throws {
        let image = try Self.bitmap(width: width, height: height, bitsPerComponent: 16)
        #expect(FilePreviewThumbnail.fitting(image, within: 128) === image)
    }

    @Test func aTypeIconRowTileHoldsNoMorePixelsThanAsked() async throws {
        FilePreviewThumbnail.purgeRows()
        let tile = try #require(await FilePreviewThumbnail.loadAsync(Self.calculator, maxPixel: 64))
        let pixels = try #require(tile.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #expect(max(pixels.width, pixels.height) <= 128)
        #expect(FilePreviewThumbnail.cached(Self.calculator, maxPixel: 64) != nil)
        FilePreviewThumbnail.purgeRows()
        #expect(FilePreviewThumbnail.cached(Self.calculator, maxPixel: 64) == nil)
    }
}
