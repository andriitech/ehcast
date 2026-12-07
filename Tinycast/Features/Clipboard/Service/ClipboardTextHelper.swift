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
        if CommandLine.arguments.count == 5, CommandLine.arguments[1] == "pasteboard-image" {
            exit(writePasteboardImage() ? 0 : 1)
        }
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "image-png" {
            exit(writePNGFromInput() ? 0 : 1)
        }
        if CommandLine.arguments.count == 6, CommandLine.arguments[1] == "paste-image" {
            exit(publishImage() ? 0 : 1)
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

    /// `pasteboard-image <board> <count> <path>`: a read TIFF stays cached, so only a helper reads.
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
        return write(png, to: CommandLine.arguments[4])
    }

    /// `image-png <destination>`: TIFF bytes on stdin, the same pixels written there as PNG.
    private static func writePNGFromInput() -> Bool {
        guard let data = try? FileHandle.standardInput.readToEnd(),
            let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
        else { return false }
        return write(png, to: CommandLine.arguments[2])
    }

    /// `paste-image <board> <count> <png> <marker>`: the board keeps the bytes after this exits.
    private static func publishImage() -> Bool {
        let board = NSPasteboard(name: NSPasteboard.Name(CommandLine.arguments[2]))
        let png = URL(fileURLWithPath: CommandLine.arguments[4])
        let marker = NSPasteboard.PasteboardType(CommandLine.arguments[5])
        guard let changeCount = Int(CommandLine.arguments[3]),
            let data = try? Data(contentsOf: png, options: .mappedIfSafe),
            // A copy made while this launched is newer than the paste, so it keeps the board.
            board.changeCount == changeCount
        else { return false }
        board.clearContents()
        board.declareTypes([.png, .fileURL, marker], owner: nil)
        return board.setData(data, forType: .png)
            && board.setData(png.dataRepresentation, forType: .fileURL)
            && board.setData(Data(), forType: marker)
    }

    /// Not atomic: the app removes `path` after any failure, but can't find a killed helper's temp.
    private static func write(_ png: Data, to path: String) -> Bool {
        (try? png.write(to: URL(fileURLWithPath: path))) != nil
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
