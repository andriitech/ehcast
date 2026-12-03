import AppKit
import ImageIO
import UniformTypeIdentifiers

@main
nonisolated enum ClipboardTextHelper {
    static func main() async {
        if CommandLine.arguments.count == 5, CommandLine.arguments[1] == "thumbnail" {
            exit(writeThumbnail() ? 0 : 1)
        }
        if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "html" {
            exit(writePlainTextFromHTML() ? 0 : 1)
        }
        if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "pasteboard-image" {
            exit(writePasteboardImage() ? 0 : 1)
        }
        if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "image-png" {
            exit(writePNGFromInput() ? 0 : 1)
        }
        guard CommandLine.arguments.count == 3,
            ["image", "pdf"].contains(CommandLine.arguments[1])
        else { exit(2) }
        do {
            let text = try await ClipboardTextExtractor.extract(
                at: URL(fileURLWithPath: CommandLine.arguments[2]),
                isPDF: CommandLine.arguments[1] == "pdf")
            try FileHandle.standardOutput.write(contentsOf: Data(text.utf8))
        } catch {
            exit(1)
        }
    }

    /// `html`: HTML on stdin, its plain text on stdout. The importer needs the main thread.
    @MainActor private static func writePlainTextFromHTML() -> Bool {
        guard let html = try? FileHandle.standardInput.readToEnd(),
            let text = NSAttributedString(html: html, documentAttributes: nil)?.string
        else { return false }
        return (try? FileHandle.standardOutput.write(contentsOf: Data(text.utf8))) != nil
    }

    /// `pasteboard-image <board> <changeCount>`: that copy's image as PNG on stdout. Reading a big
    /// TIFF costs about three copies of it, and AppKit caches one, so only this process may read it.
    private static func writePasteboardImage() -> Bool {
        let board = NSPasteboard(name: NSPasteboard.Name(CommandLine.arguments[2]))
        guard let changeCount = Int(CommandLine.arguments[3]), board.changeCount == changeCount,
            let type = board.availableType(from: [.png, .tiff]),
            let data = board.data(forType: type),
            let png =
                type == .png
                ? data : NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]),
            // A copy that landed mid-read would record its pixels under the earlier copy.
            board.changeCount == changeCount
        else { return false }
        return (try? FileHandle.standardOutput.write(contentsOf: png)) != nil
    }

    /// `image-png`: TIFF bytes on stdin, the same pixels as PNG on stdout.
    private static func writePNGFromInput() -> Bool {
        guard let data = try? FileHandle.standardInput.readToEnd(),
            let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
        else { return false }
        return (try? FileHandle.standardOutput.write(contentsOf: png)) != nil
    }

    /// `thumbnail <source> <copy> <edge>`: the full-size decode's memory leaves with this process.
    private static func writeThumbnail() -> Bool {
        let source = URL(fileURLWithPath: CommandLine.arguments[2])
        let copy = URL(fileURLWithPath: CommandLine.arguments[3])
        guard let edge = Int(CommandLine.arguments[4]),
            let image = CGImageSourceCreateWithURL(source as CFURL, nil),
            let decoded = CGImageSourceCreateThumbnailAtIndex(
                image, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: edge
                ] as CFDictionary)
        else { return false }
        let data = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(
                data, UTType.png.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(destination, decoded, nil)
        guard CGImageDestinationFinalize(destination) else { return false }
        var folder = copy.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        return (try? (data as Data).write(to: copy, options: .atomic)) != nil
    }
}
