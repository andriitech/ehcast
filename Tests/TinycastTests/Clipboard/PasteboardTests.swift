import AppKit
import Testing

@testable import Tinycast

/// Every board is `NSPasteboard.withUniqueName()`: on `.general` a running Ehcast records the copy.
@MainActor
struct PasteboardTests {
    nonisolated static let cap = ClipboardManager.maxCapturedFiles

    private let boards = Boards()
    private let scratch: ScratchDirectory

    init() throws {
        scratch = try ScratchDirectory("pasteboard")
    }

    // MARK: Reading files

    /// The reported bug: Finder puts the display name on `.string` beside `public.file-url`.
    @Test func aFinderCopyReadsAsItsPathNeverItsName() throws {
        let file = try scratch.file("Screen Recording.mov")
        let board = boards.make()
        board.declareTypes([.fileURL, .string], owner: nil)
        board.setData(file.dataRepresentation, forType: .fileURL)
        board.setString("Screen Recording.mov", forType: .string)
        #expect(ClipboardManager.fileURLs(on: board, volatileRoots: []) == [file.path])
    }

    @Test func aURLAndADisplayNameOnOneItemReadAsTheFile() throws {
        let file = try scratch.file("Ehcast-Settings-2026-08-20.json")
        let item = NSPasteboardItem()
        item.setData(file.dataRepresentation, forType: .fileURL)
        item.setString(file.lastPathComponent, forType: .string)
        let board = boards.make()
        board.writeObjects([item])
        #expect(PasteboardFiles.urls(on: board) == [file])
    }

    @Test func aFileURLCarriedAsAStringReadsAsTheFile() throws {
        let file = try scratch.file("Ehcast-Settings-2026-08-20.json")
        let item = NSPasteboardItem()
        item.setString(file.absoluteString, forType: .fileURL)
        let board = boards.make()
        board.writeObjects([item])
        #expect(PasteboardFiles.urls(on: board) == [file])
    }

    @Test func aBareFileNameIsTextNotAFile() {
        let board = boards.text("Ehcast-Settings-2026-08-20.json")
        #expect(PasteboardFiles.urls(on: board).isEmpty)
    }

    /// Reversed, so inserting in order leaves the first file copied leading the history.
    @Test func severalFilesReadBackReversed() throws {
        let urls = try ["a.txt", "b.txt", "c.txt"].map { try scratch.file($0) }
        let board = try boards.files(urls)
        #expect(ClipboardManager.fileURLs(on: board, volatileRoots: []) == urls.map(\.path).reversed())
    }

    /// Only a real file URL counts, so a copied link stays a link.
    @Test(arguments: ["https://example.com/report.pdf", "just some prose"])
    func textIsNotAFile(_ text: String) {
        #expect(ClipboardManager.fileURLs(on: boards.text(text)) == nil)
    }

    @Test func anEmptyBoardReadsAsNoFiles() {
        #expect(ClipboardManager.fileURLs(on: boards.make()) == nil)
    }

    /// An app staging a temp file beside better inline content keeps the inline content.
    @Test(arguments: [URL(filePath: "/private/tmp"), FileManager.default.temporaryDirectory])
    func aFileInAShippedVolatileRootIsNotDurable(_ parent: URL) throws {
        let volatile = try ScratchDirectory("pasteboard-volatile", in: parent)
        let board = try boards.files([try volatile.file("staged.png")])
        #expect(ClipboardManager.fileURLs(on: board) == nil)
    }

    @Test func aMissingFileIsNotDurable() throws {
        let board = try boards.files([URL(filePath: "/nowhere/\(UUID().uuidString).txt")])
        #expect(ClipboardManager.fileURLs(on: board) == nil)
    }

    // MARK: A copy staged in the copying app's container

    struct ContainerCopy: Sendable, CustomTestStringConvertible {
        let staged: Bool
        let pixels: Bool
        let source: String?
        let keepsFile: Bool
        let testDescription: String
    }

    @Test(arguments: [
        ContainerCopy(
            staged: true, pixels: true, source: "com.example.chat", keepsFile: false,
            testDescription: "staged in the copier's container beside pixels: falls through"),
        ContainerCopy(
            staged: true, pixels: false, source: "com.example.chat", keepsFile: true,
            testDescription: "staged without pixels: stays a file"),
        ContainerCopy(
            staged: true, pixels: true, source: "com.apple.finder", keepsFile: true,
            testDescription: "copied by another app: stays a file"),
        ContainerCopy(
            staged: true, pixels: true, source: nil, keepsFile: true,
            testDescription: "no known source: stays a file"),
        ContainerCopy(
            staged: false, pixels: true, source: "com.example.chat", keepsFile: true,
            testDescription: "outside the copier's container: stays a file")
    ])
    func aContainerCopyBesidePixelsFallsThroughToThem(_ copy: ContainerCopy) throws {
        let containers = scratch.url.appending(path: "Containers", directoryHint: .isDirectory)
        let file =
            copy.staged
            ? try scratch.file("Containers/com.example.chat/temp/photo.jpg")
            : try scratch.file("photo.jpg")
        let item = NSPasteboardItem()
        item.setData(file.dataRepresentation, forType: .fileURL)
        if copy.pixels { item.setData(Data("tiff".utf8), forType: .tiff) }
        let board = boards.make()
        board.writeObjects([item])
        let roots = ClipboardManager.volatileRoots(
            on: board, copiedFrom: copy.source, containers: Self.unprefixed(containers) + "/", roots: [])
        #expect(
            ClipboardManager.fileURLs(on: board, volatileRoots: roots) == (copy.keepsFile ? [file.path] : nil)
        )
    }

    @Test func pixelsAddOnlyTheCopyingAppsOwnContainerToTheShippedRoots() {
        let board = boards.make()
        board.declareTypes([.png], owner: nil)
        board.setData(Data("png".utf8), forType: .png)
        #expect(
            ClipboardManager.volatileRoots(on: board, copiedFrom: "com.example.chat")
                == ClipboardManager.volatileRoots + [
                    NSHomeDirectory() + "/Library/Containers/com.example.chat/"
                ])
    }

    @Test func withoutPixelsTheShippedRootsStand() {
        #expect(
            ClipboardManager.volatileRoots(on: boards.make(), copiedFrom: "com.example.chat")
                == ClipboardManager.volatileRoots)
    }

    // MARK: The capture cap

    @Test(arguments: [1, cap - 1, cap, cap + 1, 40])
    func theFirstDurableFilesStayReversedUpToTheCap(_ count: Int) throws {
        let urls = try (0..<40).map { try scratch.file("f\($0).txt") }
        let board = try boards.files(Array(urls.prefix(count)))
        #expect(
            ClipboardManager.fileURLs(on: board, volatileRoots: [])
                == Array(urls.prefix(min(count, Self.cap)).map(\.path).reversed()))
    }

    @Test func missingVolatileAndBrokenTargetsFallThrough() throws {
        let fixture = try RejectedFiles(in: scratch)
        let board = try boards.files(fixture.rejected)
        #expect(ClipboardManager.fileURLs(on: board, volatileRoots: [fixture.volatileRoot]) == nil)
    }

    @Test func rejectedFilesDoNotConsumeTheCapAndLinksAndDuplicatesKeepTheirOrder() throws {
        let fixture = try RejectedFiles(in: scratch)
        let mixed = Array(repeating: fixture.missing, count: 40) + fixture.rejected + fixture.accepted
        let board = try boards.files(mixed)
        #expect(
            ClipboardManager.fileURLs(on: board, volatileRoots: [fixture.volatileRoot])
                == Array(fixture.accepted.prefix(Self.cap).map(\.standardizedFileURL.path).reversed()))
    }

    // MARK: The bounded reader

    @Test func theAttachmentReaderStaysUncapped() throws {
        let urls = Self.hundredURLs
        #expect(PasteboardFiles.urls(on: try boards.files(urls)) == urls)
    }

    @Test(arguments: [-1, 0, 1, cap - 1, cap, cap + 1, 100, Int.max])
    func aLimitBoundsTheResultAndTheDecoding(_ limit: Int) throws {
        let urls = Self.hundredURLs
        let board = try boards.files(urls)
        var visited: [URL] = []
        let matched = PasteboardFiles.urls(on: board, limit: limit) { url in
            visited.append(url)
            return true
        }
        let expected = Array(urls.prefix(max(0, limit)))
        #expect(matched == expected)
        #expect(visited == expected)
    }

    @Test func rejectedURLsDoNotConsumeTheLimit() throws {
        let urls = Self.hundredURLs
        let board = try boards.files(urls)
        var visited: [URL] = []
        let matched = PasteboardFiles.urls(on: board, limit: Self.cap) { url in
            visited.append(url)
            return visited.count > 40
        }
        #expect(matched == Array(urls[40..<(40 + Self.cap)]))
        #expect(visited == Array(urls.prefix(40 + Self.cap)))
    }

    // MARK: Rich text

    @Test func htmlReadsAsItsTextWithoutItsStyle() async throws {
        let markup = "<style>p{}</style><p>brew update</p><div>ls &amp;&amp; pwd</div>"
        let board = boards.make()
        board.declareTypes([.html], owner: nil)
        board.setString(markup, forType: .html)
        #expect(ClipboardManager.richText(on: board) == .html(Data(markup.utf8)))
        let text = try await ClipboardTextWorker.plainText(fromHTML: Data(markup.utf8))
        #expect(text == "brew update\nls && pwd\n")
    }

    /// The importer pins WebKit for the life of whichever process runs it, so it must be the helper.
    @Test func importingHTMLLoadsNoWebKitHere() async throws {
        let before = Self.loadedWebKitImages()
        _ = try await ClipboardTextWorker.plainText(fromHTML: Data("<p>hello</p>".utf8))
        #expect(Self.loadedWebKitImages() == before)
    }

    @Test func htmlUpToTheLimitCrossesThePipeWhole() async throws {
        let markup = String(repeating: "<p>x</p>", count: 30_000)
        let board = boards.make()
        board.declareTypes([.html], owner: nil)
        board.setString(markup, forType: .html)
        #expect(ClipboardManager.richText(on: board) != nil)
        let text = try await ClipboardTextWorker.plainText(fromHTML: Data(markup.utf8))
        #expect(text == String(repeating: "x\n", count: 30_000))
    }

    @Test func aFailedHTMLImportThrows() async {
        await #expect(throws: ClipboardTextWorker.Failure.self) {
            try await ClipboardTextWorker.plainText(
                fromHTML: Data("<p>x</p>".utf8), executable: URL(filePath: "/usr/bin/false"))
        }
    }

    /// The helper takes a few hundred milliseconds, and a copy made meanwhile must not jump ahead.
    @Test func aCopyMadeWhileHTMLConvertsLandsAfterIt() async throws {
        let capture = try Capture(boards.text("before"), in: scratch)
        capture.manager.start()
        capture.writeHTML("<p>copied first</p>")
        capture.pollNow()
        capture.write("copied second")
        capture.pollNow()
        #expect(capture.manager.hasPendingCopies)
        #expect(capture.store.items.isEmpty)
        await capture.manager.landPendingCopies(within: .seconds(30))
        #expect(!capture.manager.hasPendingCopies)
        #expect(capture.store.items.map(\.text) == ["copied second", "copied first\n"])
    }

    /// Quitting waits on this, so a copy polled behind an HTML conversion is not lost.
    @Test func aBoundedLandingRecordsACopyWaitingBehindHTMLAndStopsAtItsLimit() async throws {
        let capture = try Capture(boards.text("before"), in: scratch)
        capture.manager.start()
        capture.writeHTML("<p>copied first</p>")
        capture.pollNow()
        capture.write("copied second")
        capture.pollNow()
        await capture.manager.landPendingCopies(within: .zero)
        #expect(capture.manager.hasPendingCopies)
        await capture.manager.landPendingCopies(within: .seconds(30))
        #expect(!capture.manager.hasPendingCopies)
        #expect(capture.store.items.map(\.text) == ["copied second", "copied first\n"])
    }

    /// One conversion stuck in its helper would otherwise hold every copy made after it.
    @Test func aCopyBehindAConversionPastTheOvertakeLimitLandsWithoutIt() async throws {
        let capture = try Capture(boards.text("before"), in: scratch, overtakeAfter: .zero)
        capture.manager.start()
        capture.writeHTML("<p>copied first</p>")
        capture.pollNow()
        capture.write("copied second")
        capture.pollNow()

        await capture.manager.landPendingCopies(within: .seconds(30))
        #expect(capture.store.items.map(\.text) == ["copied second"])
        let deadline = ContinuousClock.now + .seconds(30)
        while capture.store.items.count < 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(capture.store.items.map(\.text) == ["copied first\n", "copied second"])
    }

    /// Paste Sequentially waits on this before it reads history, so the walk starts at the copy.
    @Test func landingAfterADrainRecordsAnHTMLCopyMadeJustBefore() async throws {
        let capture = try Capture(boards.text("before"), in: scratch)
        capture.manager.start()
        capture.writeHTML("<p>copied just before the press</p>")
        capture.manager.prepareForTinycastPasteboardMutation()
        capture.write("Ehcast's own paste")
        await capture.manager.landPendingCopies(within: .seconds(30))
        #expect(capture.store.items.map(\.text) == ["copied just before the press\n"])
    }

    @Test func rtfReadsAsItsText() {
        let source = NSAttributedString(string: "from rtf")
        let board = boards.make()
        board.declareTypes([.rtf], owner: nil)
        board.setData(
            source.rtf(from: NSRange(location: 0, length: source.length), documentAttributes: [:]),
            forType: .rtf)
        #expect(ClipboardManager.richText(on: board) == .text("from rtf"))
    }

    @Test func oversizedHTMLIsSkipped() {
        let board = boards.make()
        board.declareTypes([.html], owner: nil)
        board.setString(String(repeating: "<p>x</p>", count: 40_000), forType: .html)
        #expect(ClipboardManager.richText(on: board) == nil)
    }

    @Test func anEmptyBoardHasNoRichText() {
        #expect(ClipboardManager.richText(on: boards.make()) == nil)
    }

    // MARK: Images

    /// The helper reads the board by name, so a private board stands in for the general one.
    @Test func aCopiedTIFFIsWrittenAsAPNGOfTheSamePixels() async throws {
        let board = boards.make()
        board.declareTypes([.tiff], owner: nil)
        board.setData(try Self.bitmap(width: 6, height: 4).tiffRepresentation, forType: .tiff)
        let blob = scratch.url.appending(path: "copied.png")
        try await ClipboardTextWorker.writePNG(
            fromPasteboard: board.name.rawValue, changeCount: board.changeCount, to: blob)
        let png = try Data(contentsOf: blob)
        #expect(png.starts(with: [0x89, 0x50, 0x4E, 0x47]))
        let decoded = try #require(NSBitmapImageRep(data: png))
        #expect((decoded.pixelsWide, decoded.pixelsHigh) == (6, 4))
        let pixel = try #require(decoded.colorAt(x: 1, y: 1))
        #expect(pixel.redComponent > 0.99 && pixel.greenComponent < 0.01)
    }

    @Test func aCopiedPNGIsWrittenUntouched() async throws {
        let original = try #require(
            try Self.bitmap(width: 3, height: 3).representation(using: .png, properties: [:]))
        let board = boards.make()
        board.declareTypes([.png, .tiff], owner: nil)
        board.setData(original, forType: .png)
        board.setData(Data("not an image".utf8), forType: .tiff)
        let blob = scratch.url.appending(path: "copied.png")
        try await ClipboardTextWorker.writePNG(
            fromPasteboard: board.name.rawValue, changeCount: board.changeCount, to: blob)
        #expect(try Data(contentsOf: blob) == original)
    }

    /// The poll that saw the pixels may be overtaken by the next copy before the helper reads them.
    @Test func aBoardThatMovedOnWritesNoImage() async throws {
        let board = boards.make()
        board.declareTypes([.tiff], owner: nil)
        board.setData(try Self.bitmap(width: 2, height: 2).tiffRepresentation, forType: .tiff)
        let seen = board.changeCount
        board.declareTypes([.tiff], owner: nil)
        board.setData(try Self.bitmap(width: 2, height: 2).tiffRepresentation, forType: .tiff)
        let blob = scratch.url.appending(path: "copied.png")
        await #expect(throws: ClipboardTextWorker.Failure.self) {
            try await ClipboardTextWorker.writePNG(
                fromPasteboard: board.name.rawValue, changeCount: seen, to: blob)
        }
        #expect(!FileManager.default.fileExists(atPath: blob.path))
    }

    @Test func aBoardWithoutPixelsWritesNoImage() async {
        let board = boards.text("no pixels")
        let blob = scratch.url.appending(path: "copied.png")
        await #expect(throws: ClipboardTextWorker.Failure.self) {
            try await ClipboardTextWorker.writePNG(
                fromPasteboard: board.name.rawValue, changeCount: board.changeCount, to: blob)
        }
        #expect(!FileManager.default.fileExists(atPath: blob.path))
    }

    /// The reported loss: Ehcast's own write lands before any helper could read the copy.
    @Test func anImageCopiedJustBeforeEhcastWritesStillReachesHistory() async throws {
        let capture = try Capture(boards.text("before"), in: scratch)
        capture.manager.start()
        capture.writeImage(try #require(Self.bitmap(width: 5, height: 3).tiffRepresentation), as: .tiff)
        capture.manager.prepareForTinycastPasteboardMutation()
        capture.write("Ehcast's own paste")
        let image = try await Self.firstImage(in: capture.store)
        #expect(Self.blobs(in: capture.store) == [URL(filePath: image).lastPathComponent])
        let decoded = try #require(NSBitmapImageRep(data: try Data(contentsOf: URL(filePath: image))))
        #expect((decoded.pixelsWide, decoded.pixelsHigh) == (5, 3))
    }

    /// The helper writes the blob before the landing checks the capture, so a clear must delete it.
    @Test func anImageClearedWhileItLandsLeavesNoBlob() async throws {
        let capture = try Capture(boards.text("before"), in: scratch)
        capture.manager.start()
        capture.writeImage(try #require(Self.bitmap(width: 4, height: 4).tiffRepresentation), as: .tiff)
        capture.pollNow()
        capture.store.clearAll()
        await capture.manager.landPendingCopies(within: .seconds(30))
        #expect(capture.store.items.isEmpty)
        #expect(Self.blobs(in: capture.store).isEmpty)
    }

    /// No drain kept the bytes, so the helper finds the next copy and the landing is dropped.
    @Test func anImageOvertakenBeforeItsReadLeavesNoBlob() async throws {
        let capture = try Capture(boards.text("before"), in: scratch)
        capture.manager.start()
        capture.writeImage(try #require(Self.bitmap(width: 4, height: 4).tiffRepresentation), as: .tiff)
        capture.pollNow()
        capture.write("copied next")
        capture.pollNow()
        await capture.manager.landPendingCopies(within: .seconds(30))
        #expect(capture.store.items.map(\.text) == ["copied next"])
        #expect(Self.blobs(in: capture.store).isEmpty)
    }

    /// The poll's helper is still reading when the drain takes the bytes, so only one may record it.
    @Test func aDrainOvertakingTheHelpersReadRecordsTheImageOnce() async throws {
        let capture = try Capture(boards.text("before"), in: scratch)
        capture.manager.start()
        let png = try #require(Self.bitmap(width: 2, height: 2).representation(using: .png, properties: [:]))
        capture.writeImage(png, as: .png)
        // The poll hands the image to the helper.
        capture.pollNow()
        capture.manager.prepareForTinycastPasteboardMutation()
        _ = try await Self.firstImage(in: capture.store)
        // The board never moved, so the helper's read succeeds: give it time to land a second row.
        try await Task.sleep(for: .seconds(3))
        #expect(capture.store.items.count(where: { $0.imagePath != nil }) == 1)
    }

    /// The image's read and blob write take a moment; a text copied meanwhile still lands above it.
    @Test func aTextCopiedWhileAnImageLandsLandsAboveIt() async throws {
        let capture = try Capture(boards.text("before"), in: scratch)
        capture.manager.start()
        let png = try #require(Self.bitmap(width: 2, height: 2).representation(using: .png, properties: [:]))
        capture.writeImage(png, as: .png)
        // The drain keeps the bytes, so the copy below can't beat the helper's read to the board.
        capture.manager.prepareForTinycastPasteboardMutation()
        capture.write("copied after the image")
        capture.pollNow()
        #expect(capture.manager.hasPendingCopies)
        await capture.manager.landPendingCopies(within: .seconds(30))
        #expect(capture.store.items.map(\.text) == ["copied after the image", nil])
        #expect(capture.store.items.last?.imagePath != nil)
    }

    /// Paste Sequentially waits on the chain after its drain, so the walk starts at the image.
    @Test func landingAfterADrainRecordsAnImageCopiedJustBefore() async throws {
        let capture = try Capture(boards.text("before"), in: scratch)
        capture.manager.start()
        capture.writeImage(try #require(Self.bitmap(width: 3, height: 3).tiffRepresentation), as: .tiff)
        capture.manager.prepareForTinycastPasteboardMutation()
        #expect(capture.manager.hasPendingCopies)
        capture.write("Ehcast's own paste")
        await capture.manager.landPendingCopies(within: .seconds(30))
        #expect(capture.store.items.count == 1)
        #expect(capture.store.items.first?.imagePath != nil)
    }

    // MARK: Writing entries back

    @Test func aFileEntryWritesBackAsTheFileAndItsPath() async throws {
        let file = try scratch.file("report.pdf")
        let store = ClipboardStore(directory: scratch.url.appending(path: "store"))
        store.addFiles([file.path], sourceBundleID: nil)
        let board = boards.make()
        #expect(await Paster.write(try #require(store.items.first), store: store, to: board))
        let read = board.readObjects(forClasses: [NSURL.self]) as? [URL]
        #expect(read?.first?.path == file.path)
        #expect(board.string(forType: .string) == file.path)
        #expect(board.types?.contains(ClipboardManager.internalType) == true)
    }

    @Test func aVanishedFileWritesNothingAndLeavesTheBoardAlone() async throws {
        let store = ClipboardStore(directory: scratch.url.appending(path: "store"))
        store.addFiles(["/nowhere/\(UUID().uuidString).txt"], sourceBundleID: nil)
        let board = boards.text("untouched")
        #expect(await !Paster.write(try #require(store.items.first), store: store, to: board))
        #expect(board.string(forType: .string) == "untouched")
    }

    /// A text-only receiver ignores image data, so the stored file goes out beside it.
    @Test func anImageEntryWritesBackAsItsDataAndItsFileButNoText() async throws {
        let image = try scratch.file("shot.png", contents: "png")
        let store = ClipboardStore(directory: scratch.url.appending(path: "store"))
        store.importEntries([ClipboardItem(imagePath: image.path, sourceBundleID: nil)])
        let board = boards.make()
        #expect(await Paster.write(try #require(store.items.first), store: store, to: board))
        #expect(board.data(forType: .png) == Data("png".utf8))
        let read = board.readObjects(forClasses: [NSURL.self]) as? [URL]
        #expect(read?.first?.path == image.path)
        #expect(board.string(forType: .string) == nil)
        #expect(board.types?.contains(ClipboardManager.internalType) == true)
    }

    /// The image's helper write suspends; the text copy must wait for it, not land under it.
    @Test func aCopyMadeWhileAnImageIsWrittenLandsAfterIt() async throws {
        let image = try scratch.file("shot.png", contents: "png")
        let store = ClipboardStore(directory: scratch.url.appending(path: "store"))
        store.importEntries([ClipboardItem(imagePath: image.path, sourceBundleID: nil)])
        let imageItem = try #require(store.items.first)
        store.addText("copied second", sourceBundleID: nil)
        let textItem = try #require(store.items.first { $0.kind == .text })
        let board = boards.make()

        let first = Task.immediate { await Paster.copy(imageItem, store: store, to: board) }
        let second = Task.immediate { await Paster.copy(textItem, store: store, to: board) }

        #expect(await first.value)
        #expect(await second.value)
        #expect(board.string(forType: .string) == "copied second")
        #expect(board.data(forType: .png) == nil)
    }

    /// The helper takes ~65–220 ms to launch; a copy made in that time is newer than the paste.
    @Test func anImagePasteLeavesACopyMadeWhileItsHelperLaunched() async throws {
        let image = try scratch.file("shot.png", contents: "png")
        let store = ClipboardStore(directory: scratch.url.appending(path: "store"))
        store.importEntries([ClipboardItem(imagePath: image.path, sourceBundleID: nil)])
        let item = try #require(store.items.first)
        let board = boards.make()

        let paste = Task.immediate { await Paster.write(item, store: store, to: board) }
        board.clearContents()
        board.setString("copied meanwhile", forType: .string)

        #expect(await !paste.value)
        #expect(board.string(forType: .string) == "copied meanwhile")
        #expect(board.data(forType: .png) == nil)
    }

    @Test func aVanishedImageWritesNothingAndLeavesTheBoardAlone() async throws {
        let store = ClipboardStore(directory: scratch.url.appending(path: "store"))
        store.importEntries([ClipboardItem(imagePath: "/nowhere/\(UUID().uuidString).png", sourceBundleID: nil)])
        let board = boards.text("untouched")
        #expect(await !Paster.write(try #require(store.items.first), store: store, to: board))
        #expect(board.string(forType: .string) == "untouched")
    }

    // MARK: Pausing while nobody can copy

    @Test func aLockStopsThePollAndUnlockingRecordsACopyMadeJustBeforeIt() throws {
        let capture = try Capture(boards.text("before"), in: scratch)
        capture.manager.start()
        capture.write("copied just before the lock")
        capture.post(.screenIsLocked)
        #expect(!capture.manager.isPolling)
        #expect(capture.store.items.isEmpty)
        capture.post(.screenIsUnlocked)
        #expect(capture.manager.isPolling)
        #expect(capture.store.items.map(\.text) == ["copied just before the lock"])
    }

    @Test func aSleepingDisplayStopsThePollAndWakingRecordsTheCopy() throws {
        let capture = try Capture(boards.text("before"), in: scratch)
        capture.manager.start()
        capture.post(NSWorkspace.screensDidSleepNotification)
        #expect(!capture.manager.isPolling)
        capture.write("copied while dark")
        capture.post(NSWorkspace.screensDidWakeNotification)
        #expect(capture.manager.isPolling)
        #expect(capture.store.items.map(\.text) == ["copied while dark"])
    }

    @Test func wakingTheDisplayBehindALockKeepsThePollStopped() throws {
        let capture = try Capture(boards.text("before"), in: scratch)
        capture.manager.start()
        capture.post(.screenIsLocked)
        capture.post(NSWorkspace.screensDidSleepNotification)
        capture.post(NSWorkspace.screensDidWakeNotification)
        #expect(!capture.manager.isPolling)
        capture.post(.screenIsUnlocked)
        #expect(capture.manager.isPolling)
    }

    /// Another session's copy is not this user's, so coming back re-baselines instead of recording.
    @Test func returningFromAnotherSessionRecordsNothingCopiedThere() throws {
        let capture = try Capture(boards.text("before"), in: scratch)
        capture.manager.start()
        capture.post(NSWorkspace.sessionDidResignActiveNotification)
        capture.post(.screenIsLocked)
        capture.write("copied in another session")
        capture.post(NSWorkspace.sessionDidBecomeActiveNotification)
        #expect(!capture.manager.isPolling)
        capture.post(.screenIsUnlocked)
        #expect(capture.manager.isPolling)
        #expect(capture.store.items.isEmpty)
    }

    @Test func anUnlockWithoutALockLeavesTheRunningPollAlone() throws {
        let capture = try Capture(boards.text("before"), in: scratch)
        capture.manager.start()
        capture.write("waits for the next tick")
        capture.post(.screenIsUnlocked)
        #expect(capture.manager.isPolling)
        #expect(capture.store.items.isEmpty)
    }

    /// The unlock notification is undocumented; one that never comes must not stop capture for good.
    @Test func anAppSwitchAfterAMissedUnlockResumesThePoll() throws {
        var locked = true
        let capture = try Capture(boards.text("before"), in: scratch, isScreenLocked: { locked })
        capture.manager.start()
        capture.post(.screenIsLocked)
        capture.post(NSWorkspace.didActivateApplicationNotification)
        #expect(!capture.manager.isPolling)

        locked = false
        capture.write("copied after the unlock")
        capture.post(NSWorkspace.didActivateApplicationNotification)

        #expect(capture.manager.isPolling)
        #expect(capture.store.items.map(\.text) == ["copied after the unlock"])
    }

    @Test func anAppSwitchLeavesASleepPauseToTheWake() throws {
        let capture = try Capture(boards.text("before"), in: scratch)
        capture.manager.start()
        capture.post(NSWorkspace.screensDidSleepNotification)
        capture.post(NSWorkspace.didActivateApplicationNotification)
        #expect(!capture.manager.isPolling)
    }

    @Test func stoppedCaptureStaysStoppedThroughAnUnlock() throws {
        let capture = try Capture(boards.text("before"), in: scratch)
        capture.manager.start()
        capture.post(.screenIsLocked)
        capture.manager.stop()
        capture.write("copied while off")
        capture.post(.screenIsUnlocked)
        #expect(!capture.manager.isPolling)
        #expect(capture.store.items.isEmpty)
    }

    // MARK: Fixtures

    nonisolated static let hundredURLs = (0..<100).map { URL(filePath: "/fixture/\($0).txt") }

    /// `/private/tmp` and `/tmp` are one folder; the roots are spelled without the prefix.
    nonisolated static func unprefixed(_ directory: URL) -> String {
        let path = directory.resolvingSymlinksInPath().path
        return path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path
    }

    /// Opaque red, so a decoded copy can be told from an empty one.
    private static func bitmap(width: Int, height: Int) throws -> NSBitmapImageRep {
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: width * 4, bitsPerPixel: 32))
        for x in 0..<width {
            for y in 0..<height { rep.setColor(.init(deviceRed: 1, green: 0, blue: 0, alpha: 1), atX: x, y: y) }
        }
        return rep
    }

    /// Images land after the helper writes their blob, so a suite has to wait for the row.
    private static func firstImage(in store: ClipboardStore) async throws -> String {
        for _ in 0..<200 {
            if let path = store.items.lazy.compactMap(\.imagePath).first { return path }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("no image reached history in 10 s")
        throw CancellationError()
    }

    /// Hidden entries are the thumbnail folder, not blobs.
    private static func blobs(in store: ClipboardStore) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: store.imagesDir.path)) ?? []
        return names.filter { !$0.hasPrefix(".") }
    }

    private static func loadedWebKitImages() -> Int {
        (0..<_dyld_image_count()).count(where: { index in
            _dyld_get_image_name(index).map { String(cString: $0).contains("/WebKit.framework/") } ?? false
        })
    }
}

@MainActor
private final class Boards {
    private var made: [NSPasteboard] = []

    isolated deinit {
        for board in made { board.releaseGlobally() }
    }

    func make() -> NSPasteboard {
        let board = NSPasteboard.withUniqueName()
        made.append(board)
        return board
    }

    func text(_ text: String) -> NSPasteboard {
        let board = make()
        board.declareTypes([.string], owner: nil)
        board.setString(text, forType: .string)
        return board
    }

    func files(_ urls: [URL]) throws -> NSPasteboard {
        let board = make()
        try #require(board.writeObjects(urls as [NSURL]))
        return board
    }
}

private struct RejectedFiles {
    let missing: URL
    let rejected: [URL]
    let accepted: [URL]
    let volatileRoot: String

    init(in scratch: ScratchDirectory) throws {
        let files = try (0..<40).map { try scratch.file("f\($0).txt", contents: "file") }
        let staged = try scratch.file("volatile/staged.txt", contents: "staged")
        missing = scratch.url.appending(path: "missing.txt")
        let durableLink = try scratch.link("durable-link", to: files[0])
        let volatileLink = try scratch.link("volatile-link", to: staged)
        let brokenLink = try scratch.link("broken-link", to: missing)
        rejected = [missing, staged, volatileLink, brokenLink]
        accepted = [durableLink, files[0]] + files
        volatileRoot = PasteboardTests.unprefixed(staged.deletingLastPathComponent()) + "/"
    }
}

extension ScratchDirectory {
    fileprivate func file(_ path: String, contents: String = "x") throws -> URL {
        let file = url.appending(path: path)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: file)
        return file
    }

    fileprivate func link(_ name: String, to destination: URL) throws -> URL {
        let link = url.appending(path: name)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: destination)
        return link
    }
}

/// A manager on a private board and private notification centers, so no real lock is needed.
@MainActor
private final class Capture {
    let board: NSPasteboard
    let store: ClipboardStore
    let manager: ClipboardManager
    private let preferences: ScratchDefaults
    private let workspace = NotificationCenter()
    private let distributed = NotificationCenter()

    /// Long enough by default that a slow machine's conversion is never overtaken.
    init(
        _ board: NSPasteboard, in scratch: ScratchDirectory, overtakeAfter: Duration = .seconds(30),
        isScreenLocked: @escaping () -> Bool = { false }
    ) throws {
        self.board = board
        preferences = try ScratchDefaults("pasteboard-capture")
        store = ClipboardStore(directory: scratch.url.appending(path: "capture-\(UUID().uuidString)"))
        manager = ClipboardManager(
            store: store, settings: AppSettings(defaults: preferences.defaults, domain: preferences.name),
            pasteboard: board, workspaceCenter: workspace, distributedCenter: distributed,
            overtakeAfter: overtakeAfter, isScreenLocked: isScreenLocked)
    }

    func write(_ text: String) {
        board.declareTypes([.string], owner: nil)
        board.setString(text, forType: .string)
    }

    func writeHTML(_ markup: String) {
        board.declareTypes([.html], owner: nil)
        board.setString(markup, forType: .html)
    }

    /// Unlocking polls once, which stands in for the timer's next tick.
    func pollNow() {
        post(.screenIsLocked)
        post(.screenIsUnlocked)
    }

    func writeImage(_ data: Data, as type: NSPasteboard.PasteboardType) {
        board.declareTypes([type], owner: nil)
        board.setData(data, forType: type)
    }

    func post(_ name: Notification.Name) {
        let center = name.rawValue.hasPrefix("com.apple.screenIs") ? distributed : workspace
        center.post(name: name, object: nil)
    }
}

private extension Notification.Name {
    static let screenIsLocked = Notification.Name("com.apple.screenIsLocked")
    static let screenIsUnlocked = Notification.Name("com.apple.screenIsUnlocked")
}
