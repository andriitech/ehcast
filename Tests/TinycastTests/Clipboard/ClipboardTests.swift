import AppKit
import Foundation
import SQLite3
import Testing

@testable import Tinycast

@MainActor
struct ClipboardTests {
    @MainActor
    private final class History {
        private let scratch: ScratchDirectory
        let directory: URL
        let store: ClipboardStore
        private var reopenedStores: [ClipboardStore] = []

        init(opensDatabase: Bool = true) throws {
            scratch = try ScratchDirectory("clipboard")
            directory = scratch.url.appending(path: "history")
            store = ClipboardStore(directory: directory, opensDatabase: opensDatabase)
        }

        isolated deinit {
            for reopened in reopenedStores { reopened.close() }
            store.close()
        }

        func reopen() -> ClipboardStore {
            let reopened = ClipboardStore(directory: directory)
            reopenedStores.append(reopened)
            return reopened
        }

        func add(_ strings: String...) {
            for text in strings { store.addText(text, sourceBundleID: nil) }
        }

        func row(_ text: String) throws -> ClipboardItem {
            try #require(store.items.first { store.fullText(of: $0) == text })
        }

        func pin(_ strings: String...) throws {
            for text in strings { store.togglePinned(try row(text)) }
        }
    }

    @Test func constructingAClosedStoreDoesNotTouchItsDirectoryUntilExplicitOpen() throws {
        let history = try History(opensDatabase: false)
        #expect(!FileManager.default.fileExists(atPath: history.directory.path))

        history.store.open()

        #expect(FileManager.default.fileExists(atPath: history.store.dbURL.path))
    }

    @Test func clearAndCloseRetireImageCapturesAndTheirBlobsWhileAFreshCapturePersists() throws {
        let history = try History()
        let store = history.store

        let beforeClear = store.captureGeneration
        store.clearAll()
        try landImage(in: store, capture: beforeClear)
        let beforeClose = store.captureGeneration
        store.close()
        store.open()
        try landImage(in: store, capture: beforeClose)
        #expect(store.items.isEmpty)
        let blobs = try FileManager.default.contentsOfDirectory(atPath: store.imagesDir.path)
        #expect(blobs.isEmpty)

        try landImage(in: store, capture: store.captureGeneration)
        store.clearAll()
        try landImage(in: store, capture: store.captureGeneration)
        #expect(store.items.count == 1)
        let reopened = history.reopen()
        reopened.load()
        #expect(reopened.items.count == 1)
    }

    @Test func pinningAppendsToThePinnedSectionInPinOrder() throws {
        let history = try History()
        history.add("oldest", "middle", "newest")

        try history.pin("oldest")
        #expect(texts(in: history.store) == ["oldest", "newest", "middle"])
        try history.pin("middle")
        #expect(texts(in: history.store) == ["oldest", "middle", "newest"])
        try history.pin("newest")
        #expect(texts(in: history.store) == ["oldest", "middle", "newest"])
    }

    @Test func unpinningClearsThePinAndMakesTheRowMostRecent() throws {
        let history = try History()
        history.add("a", "b", "c")
        let original = try history.row("a")

        try history.pin("a", "a")

        #expect(texts(in: history.store) == ["a", "c", "b"])
        let unpinned = try history.row("a")
        #expect(!unpinned.isPinned)
        #expect(unpinned.createdAt > original.createdAt)
    }

    @Test func promotionKeepsPinnedRowsInPlaceAndMovesUnpinnedRows() throws {
        let history = try History()
        let store = history.store
        history.add("one", "two")
        try history.pin("one", "two")
        let pinned = try history.row("one")

        store.promote(pinned)
        #expect(texts(in: store) == ["one", "two"])
        let promoted = try history.row("one")
        #expect(promoted.createdAt == pinned.createdAt)

        history.add("three", "four")
        store.promote(try history.row("three"))
        #expect(texts(in: store) == ["one", "two", "three", "four"])
    }

    @Test func editingPreservesIdentityOrderAndPinAndUpdatesSearchAndStorage() throws {
        let history = try History()
        let store = history.store
        history.add("first draft", "pinned draft", "newest")
        try history.pin("pinned draft")
        let original = try history.row("first draft")

        let edited = try #require(try store.updateText("final copy", of: original))

        #expect(edited.id == original.id)
        #expect(texts(in: store) == ["pinned draft", "newest", "final copy"])
        #expect(store.search("draft", filter: .all).compactMap(\.text) == ["pinned draft"])
        #expect(store.search("final", filter: .all).map(\.id) == [original.id])

        _ = try store.updateText("pinned final", of: history.row("pinned draft"))
        let pinned = try history.row("pinned final")
        #expect(pinned.isPinned)

        let reopened = history.reopen()
        reopened.load()
        #expect(texts(in: reopened) == ["pinned final", "newest", "final copy"])
    }

    @Test func aDeletedRowCannotBeEditedBackIntoHistory() throws {
        let history = try History()
        history.add("first draft", "pinned draft", "newest")
        try history.pin("pinned draft")
        let deleted = try history.row("newest")
        history.store.remove(deleted)

        #expect(try history.store.updateText("ghost", of: deleted) == nil)
        #expect(!texts(in: history.store).contains("ghost"))
    }

    @Test func imageRowsCannotBeEditedAsText() throws {
        let history = try History()
        let image = ClipboardItem(imagePath: "/tmp/shot.png", sourceBundleID: nil)
        #expect(try history.store.updateText("caption", of: image) == nil)
    }

    @Test func editingHonorsTheCaptureLimitAndLeavesTheRowOnRejection() throws {
        let history = try History()
        history.add("short")
        let longest = String(repeating: "a", count: ClipboardStore.maxTextLength)
        let short = try history.row("short")
        #expect(try history.store.updateText(longest, of: short) != nil)
        let saved = try history.row(longest)

        #expect(throws: ClipboardStore.UpdateError.tooLong) {
            try history.store.updateText(longest + "a", of: saved)
        }
        #expect(texts(in: history.store) == [longest])
    }

    @Test func editingOutsideTheResidentWindowUpdatesTheSearchMemo() throws {
        let history = try History()
        let store = history.store
        store.importEntries(numberedEntries(count: 1200))
        let oldest = try #require(store.search("entry 0", filter: .all).first)
        #expect(!store.items.contains { $0.id == oldest.id })

        _ = try store.updateText("renamed oldest", of: oldest)

        #expect(store.search("entry 0", filter: .all).isEmpty)
        #expect(store.search("renamed", filter: .all).map(\.id) == [oldest.id])
    }

    @Test func retentionSparesOlderPinsInMemoryAndOnReopen() throws {
        let history = try History()
        let store = history.store
        let old = Date().addingTimeInterval(-2 * 86_400)
        store.importEntries([
            textEntry("ancient-pinned", at: old), textEntry("ancient-loose", at: old + 1),
            textEntry("fresh", at: .now)
        ])
        try history.pin("ancient-pinned")

        store.maxAge = 86_400
        store.enforceLimits()

        #expect(Set(texts(in: store)) == ["ancient-pinned", "fresh"])
        let reopened = history.reopen()
        reopened.maxAge = 86_400
        reopened.load()
        #expect(Set(texts(in: reopened)) == ["ancient-pinned", "fresh"])
    }

    @Test func aPinnedMatchLeadsEvenWhenTheFullTextLimitWouldMissIt() throws {
        let history = try History()
        let store = history.store
        let base = Date().addingTimeInterval(-10_000)
        store.importEntries(
            [textEntry("needle in the haystack", at: base)]
                + (1...259).map {
                    textEntry("haystack filler \($0)", at: base + Double($0))
                })
        try history.pin("needle in the haystack")

        let results = store.search("haystack", filter: .all)
        #expect(results.count > 200)
        #expect(results.first?.text == "needle in the haystack")
        #expect(results.filter(\.isPinned).count == 1)
        #expect(store.search("ne", filter: .all).first?.text == "needle in the haystack")
    }

    @Test(arguments: [
        (0, "", ClipboardFilter.all, "alpha one" as String?), (2, "", .all, "beta three"),
        (3, "", .all, nil), (0, "beta", .all, "beta two"), (1, "beta", .all, "beta three"),
        (2, "beta", .all, nil), (0, "", .link, nil)
    ])
    func pinnedSlotsCountOnlyVisiblePins(
        _ index: Int, _ query: String, _ filter: ClipboardFilter, _ text: String?
    )
        throws
    {
        let history = try History()
        history.add("alpha one", "beta two", "beta three", "plain text")
        try history.pin("alpha one", "beta two", "beta three")

        let row = history.store.pinnedItem(at: index, in: query, filter: filter)
        #expect(row?.text == text)
        #expect((row == nil) == (text == nil))
    }

    @Test(arguments: [
        (false, "", ClipboardFilter.all, 0), (true, "", .all, 2), (true, "  ", .all, 2),
        (true, "beta", .all, 0), (true, "", .text, 2), (true, "", .link, 0)
    ])
    func landingSkipsVisiblePinsOnlyForAnEmptyQuery(
        _ hasPins: Bool, _ query: String, _ filter: ClipboardFilter, _ expected: Int
    ) throws {
        let history = try History()
        history.add("alpha one", "beta two", "https://example.com", "beta three")
        if hasPins { try history.pin("alpha one", "beta two") }

        let index = history.store.landingIndex(in: query, filter: filter)
        #expect(index == expected)
        if hasPins, query.isEmpty, filter == .all {
            let row = try #require(history.store.search(query, filter: filter).dropFirst(index).first)
            #expect(row.text == "beta three")
        }
    }

    @Test func anAllPinnedHistoryLandsOnItsFirstRow() throws {
        let history = try History()
        history.add("alpha one", "beta two", "https://example.com", "beta three")
        try history.pin("alpha one", "beta two", "https://example.com", "beta three")
        #expect(history.store.landingIndex(in: "", filter: .all) == 0)
    }

    @Test(arguments: [
        (
            ClipboardFilter.all,
            [
                "rgb(0 255 0 / 0.5)", "#FF5733", "second.link.dev",
                "hi@apple.com", "https://apple.com", "just some prose"
            ]
        ),
        (.text, ["just some prose"]), (.color, ["rgb(0 255 0 / 0.5)", "#FF5733"]),
        (.link, ["second.link.dev", "https://apple.com"]), (.email, ["hi@apple.com"]), (.image, [])
    ])
    func typeFiltersSeparateHistoryInRecencyOrder(_ filter: ClipboardFilter, _ expected: [String]) throws {
        let history = try typedHistory()
        #expect(texts(in: history.store, filter: filter) == expected)
    }

    @Test func aPinnedLinkLeadsItsFilteredSection() throws {
        let history = try typedHistory()
        try history.pin("https://apple.com")
        #expect(texts(in: history.store, filter: .link) == ["https://apple.com", "second.link.dev"])
    }

    @Test func searchMemoDistinguishesDifferentFiltersWithTheSameQuery() throws {
        let history = try History()
        let store = history.store
        history.add("shared token prose", "shared-token.com")

        #expect(store.search("shared", filter: .all).count == 2)
        #expect(store.search("shared", filter: .link).map(\.text) == ["shared-token.com"])
        #expect(store.search("shared", filter: .text).map(\.text) == ["shared token prose"])
        #expect(store.search("shared", filter: .all).count == 2)
    }

    @Test func pinOrderAndClearedRowsSurviveReopening() throws {
        let history = try History()
        history.add("first", "second", "third")
        try history.pin("third", "first")
        let reopened = history.reopen()
        reopened.load()
        #expect(texts(in: reopened) == ["third", "first", "second"])

        let third = try #require(reopened.items.first { $0.text == "third" })
        reopened.togglePinned(third)
        #expect(texts(in: reopened) == ["first", "third", "second"])

        reopened.clearAll()
        #expect(texts(in: reopened) == ["first"])
        let afterClear = history.reopen()
        afterClear.load()
        #expect(texts(in: afterClear) == ["first"])
    }

    @Test func syncInterleavesRowsByCaptureTimeAndCanPinAndRemoveExistingRows() async throws {
        let history = try History()
        let now = Date()
        history.store.importEntries([textEntry("old", at: now - 300), textEntry("new", at: now - 100)])

        _ = await history.store.applySynced(
            [textEntry("middle", at: now - 200), textEntry("newest", at: now)], images: [:], removing: [])

        let ordered = ["newest", "new", "middle", "old"]
        #expect(texts(in: history.store) == ordered)
        let reopened = history.reopen()
        reopened.load()
        #expect(texts(in: reopened) == ordered)
        reopened.addText("copied", sourceBundleID: nil)
        #expect(texts(in: reopened).first == "copied")

        let middle = try #require(reopened.items.first { $0.text == "middle" })
        let old = try #require(reopened.items.first { $0.text == "old" })
        _ = await reopened.applySynced([middle.with(pinnedAt: .now)], images: [:], removing: [old.id])
        #expect(reopened.items.count == 4)
        let updated = try #require(reopened.items.first { $0.text == "middle" })
        #expect(updated.isPinned)
    }

    @Test func writesBehindASyncLockReturnAtOnceKeepTheirOrderAndLandOnceItLifts() throws {
        let history = try History()
        let store = history.store
        history.add("dropped", "kept")
        let long = longText(tail: "queued tail")
        let lock = try WriteLock(store.dbURL)
        let clock = ContinuousClock()

        // Each of these waited up to 5 s on main behind the lock before.
        let capture = clock.measure { store.addText("pinned", sourceBundleID: nil) }
        let queued = try clock.measure {
            store.addText(long, sourceBundleID: nil)
            store.togglePinned(try history.row("pinned"))
            store.remove(try history.row("dropped"))
        }
        #expect(capture < .milliseconds(500))
        #expect(queued < .milliseconds(100))
        #expect(store.hasPendingWrites)
        #expect(texts(in: store) == ["pinned", long, "kept"])
        let reload = clock.measure { store.load() }
        #expect(reload < .milliseconds(500))
        #expect(texts(in: store) == ["pinned", long, "kept"])

        try lock.release()
        #expect(store.flushPendingWrites())
        #expect(!store.hasPendingWrites)
        let reopened = history.reopen()
        reopened.load()
        #expect(texts(in: reopened) == ["pinned", long, "kept"])
        #expect(reopened.items.first { $0.text == "pinned" }?.isPinned == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func aQueuedCaptureLandsOnItsOwnAndAReloadItDeferredRunsThen() async throws {
        let history = try History()
        let store = history.store
        let lock = try WriteLock(store.dbURL)
        store.addText("queued", sourceBundleID: nil)
        store.load()
        let deferred = store.extractionGeneration
        var notified = 0
        store.onItemsChanged = { notified += 1 }

        try lock.release()
        while store.hasPendingWrites { try await Task.sleep(for: .milliseconds(20)) }

        #expect(notified > 0)
        #expect(store.extractionGeneration != deferred)
        #expect(texts(in: store) == ["queued"])
        let reopened = history.reopen()
        reopened.load()
        #expect(texts(in: reopened) == ["queued"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aSearchRunWhileWritesAreQueuedIsRefreshedOnceTheyLand() async throws {
        let history = try History()
        let store = history.store
        history.add("removed needle")
        let lock = try WriteLock(store.dbURL)
        store.addText("queued needle", sourceBundleID: nil)
        store.remove(try history.row("removed needle"))
        #expect(store.search("needle", filter: .all).map(\.text) == ["removed needle"])

        try lock.release()
        while store.hasPendingWrites { try await Task.sleep(for: .milliseconds(20)) }

        #expect(store.search("needle", filter: .all).map(\.text) == ["queued needle"])
    }

    @Test func closingLandsWritesStillQueued() throws {
        let history = try History()
        let lock = try WriteLock(history.store.dbURL)
        history.add("copied while syncing")
        try lock.release()

        history.store.close()

        let reopened = history.reopen()
        reopened.load()
        #expect(texts(in: reopened) == ["copied while syncing"])
    }

    /// Delete All with the feature off is open, clear, close: a clear the lock outlasts must survive.
    @Test(.timeLimit(.minutes(1)))
    func aDeleteAllALockOutlastsSurvivesTheCloseAndLandsOnTheNextOpen() throws {
        let history = try History()
        history.add("erase me")
        let lock = try WriteLock(history.store.dbURL)
        history.store.clearAll()
        history.store.close()
        #expect(history.store.hasPendingWrites)

        try lock.release()
        history.store.open()

        #expect(!history.store.hasPendingWrites)
        let reopened = history.reopen()
        reopened.load()
        #expect(texts(in: reopened).isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aDeleteAllALockOutlastsSurvivesTheCloseAndLandsAtQuit() throws {
        let history = try History()
        history.add("erase me")
        let lock = try WriteLock(history.store.dbURL)
        history.store.clearAll()
        history.store.close()

        try lock.release()
        #expect(history.store.landPendingWritesBeforeExit())

        #expect(!history.store.isOpen)
        let reopened = history.reopen()
        reopened.load()
        #expect(texts(in: reopened).isEmpty)
    }

    /// An import reloads the store with the feature off, too.
    @Test(.timeLimit(.minutes(1)))
    func aReloadWhileClosedKeepsTheWritesTheCloseCouldNotLand() throws {
        let history = try History()
        history.add("erase me")
        let lock = try WriteLock(history.store.dbURL)
        history.store.clearAll()
        history.store.close()

        history.store.load()

        #expect(history.store.hasPendingWrites)
        try lock.release()
        history.store.open()
        let reopened = history.reopen()
        reopened.load()
        #expect(texts(in: reopened).isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRetryThatFindsTheStoreClosedLeavesTheNextQueuedWriteFreeToRetry() async throws {
        let history = try History()
        history.add("erase me")
        let sync = try WriteLock(history.store.dbURL)
        history.store.clearAll()
        history.store.close()
        history.add("landed late")
        try await Task.sleep(for: .milliseconds(600))
        try sync.release()
        history.store.open()

        let next = try WriteLock(history.store.dbURL)
        history.add("copied behind the next sync")
        try next.release()
        let deadline = ContinuousClock.now + .seconds(3)
        while history.store.hasPendingWrites, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(!history.store.hasPendingWrites)
        let reopened = history.reopen()
        reopened.load()
        #expect(texts(in: reopened) == ["copied behind the next sync", "landed late"])
    }

    /// Quitting closes nothing, so the termination path lands the queue itself, waiting the lock out.
    @Test func quittingWaitsOutALockAndLandsWritesStillQueued() async throws {
        let history = try History()
        let lock = try WriteLock(history.store.dbURL)
        history.add("copied just before quitting")
        #expect(history.store.hasPendingWrites)
        // Lifts while main is inside the exit flush's busy wait, as a sync merge finishing would.
        let sync = Task.detached {
            try await Task.sleep(for: .milliseconds(300))
            try lock.release()
        }

        let wait = ContinuousClock().measure {
            #expect(history.store.landPendingWritesBeforeExit())
        }
        try await sync.value

        #expect(wait < .seconds(4))
        #expect(!history.store.hasPendingWrites)
        let reopened = history.reopen()
        reopened.load()
        #expect(texts(in: reopened) == ["copied just before quitting"])
    }

    @Test func anUnreadableDatabaseIsRebuiltAndFlaggedOnlyOnce() throws {
        let scratch = try ScratchDirectory("clipboard-corrupt")
        try Data("not a database".utf8).write(to: scratch.url.appending(path: "clipboard.sqlite3"))
        let rebuilt = ClipboardStore(directory: scratch.url)
        #expect(rebuilt.isOpen)
        #expect(rebuilt.wasRebuilt)
        #expect(!ClipboardStore(directory: scratch.url).wasRebuilt)
    }

    @Test func exportStreamsEveryRowExactlyOnceEvenOutsideTheResidentWindow() throws {
        let history = try History()
        let total = 1200
        history.store.importEntries(numberedEntries(count: total))
        #expect(history.store.items.count < total)

        var exported: [ClipboardItem] = []
        ClipboardStore.forEachStoredItem(inDatabaseAt: history.store.dbURL) { exported.append($0) }
        #expect(exported.count == total)
        #expect(Set(exported.compactMap(\.text)).count == total)
    }

    enum ImageRemoval: Sendable {
        case row, clearHistory, retention
    }

    @Test(.timeLimit(.minutes(1)), arguments: [ImageRemoval.row, .clearHistory, .retention])
    func removingAnOwnedBlobAlsoCleansUpEveryDerivative(_ removal: ImageRemoval) async throws {
        let history = try History()
        let store = history.store
        let staged = history.directory.appending(path: "blob.png")
        try Data("png".utf8).write(to: staged)
        let entry = ClipboardItem(
            imagePath: staged.path, createdAt: Date().addingTimeInterval(-2 * 86_400), sourceBundleID: nil)
        let count = ClipboardStore.importStoredItems(
            inDatabaseAt: store.dbURL, adoptingImagesInto: store.imagesDir, [entry])
        try #require(count == 1)
        store.load()
        let row = try #require(store.items.first)
        let blob = try #require(store.imageURL(for: row))
        #expect(store.ownsImage(of: row))
        let copies = try writeDerivatives(for: blob)
        let changes = try directoryChanges(at: ImageDerivative.folder(beside: blob))

        switch removal {
        case .row: store.remove(row)
        case .clearHistory: store.clearAll()
        case .retention:
            store.maxAge = 86_400
            store.enforceLimits()
        }

        for await _ in changes
        where !copies.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            break
        }
        try Task.checkCancellation()
        #expect(!copies.contains { FileManager.default.fileExists(atPath: $0.path) })
    }

    @Test func loadingSweepsDerivativesOnlyWhenTheirBlobIsGone() async throws {
        let history = try History()
        let store = history.store
        let staged = history.directory.appending(path: "kept.png")
        try Data("png".utf8).write(to: staged)
        let count = ClipboardStore.importStoredItems(
            inDatabaseAt: store.dbURL, adoptingImagesInto: store.imagesDir,
            [ClipboardItem(imagePath: staged.path, sourceBundleID: nil)])
        try #require(count == 1)
        let kept = try writeDerivatives(for: store.imagesDir.appending(path: "kept.png"))
        let orphaned = try writeDerivatives(for: store.imagesDir.appending(path: "gone.png"))

        store.load()
        await derivativeQueueDrained()

        #expect(!orphaned.contains { FileManager.default.fileExists(atPath: $0.path) })
        #expect(kept.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    @Test func reimportingAnImageLeavesExactlyOneRowAndOneOwnedBlob() throws {
        let history = try History()
        let store = history.store
        let staging = history.directory.appending(path: "staged")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let blob = staging.appending(path: "blob.png")
        let staged = ClipboardItem(imagePath: blob.path, sourceBundleID: nil)
        let bytes = Data("png".utf8)

        try bytes.write(to: blob)
        let first = ClipboardStore.importStoredItems(
            inDatabaseAt: store.dbURL, adoptingImagesInto: store.imagesDir, [staged])
        #expect(first == 1)
        try bytes.write(to: blob)
        let repeated = ClipboardStore.importStoredItems(
            inDatabaseAt: store.dbURL, adoptingImagesInto: store.imagesDir, [staged])
        #expect(repeated == 0)
        store.load()

        #expect(store.items.count == 1)
        let images = try FileManager.default.contentsOfDirectory(atPath: store.imagesDir.path)
        #expect(images == ["blob.png"])
    }

    @Test func aMultiFileCopyCreatesOneRowPerPathAndDeduplicatesARepeatedLeadingFile() throws {
        let history = try History()
        let store = history.store

        store.addFiles(["/tmp/a.png", "/tmp/b.mov", "/tmp/c.pdf"], sourceBundleID: nil)

        #expect(store.items.count == 3)
        #expect(store.items.map(\.filePath) == ["/tmp/c.pdf", "/tmp/b.mov", "/tmp/a.png"])
        store.addFiles(["/tmp/c.pdf"], sourceBundleID: nil)
        #expect(store.items.count == 3)
    }

    @Test(arguments: [
        "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType", "com.apple.is-sensitive"
    ])
    func aCopyCarryingAPrivacyMarkerIsNeverRecorded(_ marker: String) {
        let types: [NSPasteboard.PasteboardType] = [.string, .init(marker)]

        #expect(ClipboardManager.isSkipped(types))
    }

    @Test func anUnmarkedCopyIsNotSkipped() {
        #expect(!ClipboardManager.isSkipped([.string, .png, .fileURL]))
    }

    @Test(arguments: 0..<3)
    func fileBatchesStayInRecencyOrderAndKeepTheOldestPin(_ lastBatch: Int) throws {
        let history = try History()
        let store = history.store
        for index in 0..<1000 { store.addText("entry \(index)", sourceBundleID: nil) }
        let oldest = try history.row("entry 0")
        store.togglePinned(oldest)
        var latest: [String] = []
        for batch in 0...lastBatch {
            latest = (0..<32).map { "/Users/me/batch-\(batch)-\($0).txt" }
            store.addFiles(latest, sourceBundleID: nil)
        }

        #expect(store.items.count == 1000)
        #expect(store.items.prefix(latest.count).compactMap(\.filePath) == Array(latest.reversed()))
        #expect(store.items.contains { $0.id == oldest.id && $0.isPinned })
        if lastBatch == 2 {
            #expect(store.items.last(where: { !$0.isPinned })?.text == "entry 97")
            #expect(store.search("entry 1", filter: .text).contains { $0.text == "entry 1" })
        }
    }

    @Test func droppingReferencedFileRowsNeverDeletesTheFile() throws {
        let history = try History()
        let store = history.store
        let external = history.directory.appending(path: "original.txt")
        try Data("keep me".utf8).write(to: external)
        store.addFiles([external.path], sourceBundleID: nil)
        store.remove(try #require(store.items.first))
        #expect(FileManager.default.fileExists(atPath: external.path))

        store.addFiles([external.path], sourceBundleID: nil)
        store.maxAge = -1
        store.enforceLimits()
        #expect(store.items.isEmpty)
        #expect(FileManager.default.fileExists(atPath: external.path))

        store.maxAge = 86_400
        store.addFiles([external.path], sourceBundleID: nil)
        store.clearAll()
        #expect(FileManager.default.fileExists(atPath: external.path))
    }

    @Test(arguments: ["report", "downloads", "re"])
    func fileSearchMatchesTheNameAndFolderAtEitherQueryLength(_ query: String) throws {
        let history = try History()
        history.store.addFiles(["/Users/me/Downloads/Quarterly Report.pdf"], sourceBundleID: nil)
        #expect(history.store.search(query, filter: .all).count == 1)
    }

    @Test func importingFilesDeduplicatesByPathAndDoesNotAdoptBlobs() throws {
        let history = try History()
        let first = ClipboardItem(filePath: "/tmp/one.pdf", sourceBundleID: nil)
        let second = ClipboardItem(filePath: "/tmp/two.pdf", sourceBundleID: nil)

        #expect(history.store.importEntries([first, second]) == 2)
        #expect(history.store.importEntries([first]) == 0)
        #expect(history.store.items.allSatisfy { $0.imagePath == nil })
    }

    @Test func aLongTextIsResidentOnlyAsItsPreviewAndReadsBackWhole() throws {
        let history = try History()
        let now = Date()
        let texts = (0..<1000).map { longText(tail: "tail \($0)") }
        history.store.importEntries(texts.enumerated().map { textEntry($1, at: now + Double($0 - 1000)) })
        try history.pin(texts[0])
        let store = history.reopen()
        store.load()

        #expect(store.items.count == 1000)
        #expect(store.items.allSatisfy { $0.isTruncated })
        #expect(store.items.map { $0.text?.utf8.count ?? 0 }.max() == ClipboardItem.previewBytes)
        #expect(store.items.compactMap(store.fullText(of:)).sorted() == texts.sorted())
        let pinned = try #require(store.items.first { $0.isPinned })
        #expect(store.resolved(pinned)?.text == texts[0])
        #expect(store.resolved(pinned)?.isTruncated == false)
    }

    @Test func pasteDragAndPlainTextHandOverTheWholeOfALongEntry() async throws {
        let history = try History()
        let long = longText(tail: "the very end")
        history.add(long)
        let item = try #require(history.store.items.first)
        #expect(item.isTruncated)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }

        #expect(await Paster.write(item, store: history.store, to: board))

        #expect(board.string(forType: .string) == long)
        #expect(history.store.resolved(item)?.dragPayload == .text(long))
    }

    @Test func searchMatchesTheTailOfALongEntryInEveryPath() throws {
        let history = try History()
        history.add(longText(tail: "pinned-needle ű"), longText(tail: "loose-needle ő"))
        try history.pin(longText(tail: "pinned-needle ű"))
        let store = history.store

        #expect(store.search("pinned-needle", filter: .all).map(\.isPinned) == [true])
        #expect(store.search("loose-needle", filter: .all).map(\.isPinned) == [false])
        #expect(store.search("ű", filter: .all).map(\.isPinned) == [true])
        #expect(store.search("ő", filter: .all).map(\.isPinned) == [false])
        #expect(store.search("", filter: .text).count == 2)
    }

    @Test func aSearchTheLongEntrysPreviewAnswersNeverReadsItsWholeText() throws {
        let history = try History()
        let long = "preview-needle " + longText(tail: "tail-needle")
        history.add(long)
        try history.pin(long)
        try rewriteLongTexts(to: "rewritten", in: history.store.dbURL)
        let store = history.store

        #expect(store.search("preview-needle", filter: .all).map(\.isPinned) == [true])
        #expect(store.search("tail-needle", filter: .all).isEmpty)
        #expect(store.search("rewritten", filter: .all).map(\.isPinned) == [true])
    }

    @Test func aRepeatedLongCopyIsSkippedAndOneDifferingPastThePreviewIsKept() throws {
        let history = try History()
        history.add(longText(tail: "one"), longText(tail: "one"))
        #expect(history.store.items.count == 1)

        history.add(longText(tail: "two"))

        #expect(history.store.items.count == 2)
        #expect(history.store.items.allSatisfy { $0.isTruncated })
    }

    @Test func pinningPromotingAndEditingKeepALongEntryAsItsPreview() throws {
        let history = try History()
        let store = history.store
        history.add(longText(tail: "kept"), "short")
        let long = try history.row(longText(tail: "kept"))
        store.togglePinned(long)
        store.togglePinned(try history.row(longText(tail: "kept")))
        store.promote(try history.row("short"))
        let short = try history.row("short")
        let edited = try #require(try store.updateText(longText(tail: "edited"), of: short))

        #expect(store.items.allSatisfy { ($0.text?.utf8.count ?? 0) <= ClipboardItem.previewBytes })
        #expect(edited.isTruncated)
        #expect(store.fullText(of: edited) == longText(tail: "edited"))
        #expect(store.fullText(of: try history.row(longText(tail: "kept"))) == longText(tail: "kept"))
    }

    @Test func aPreviewEndsOnAScalarAndClassifiesAsTheWholeText() throws {
        let link = "https://apple.co/" + String(repeating: "é", count: 1500)
        let item = ClipboardItem(text: link, sourceBundleID: nil).previewed
        let preview = try #require(item.text)

        #expect(item.isTruncated)
        #expect(preview.utf8.count == ClipboardItem.previewBytes - 1)
        #expect(link.hasPrefix(preview))
        #expect(item.textForm == .plain)
        #expect(item.colorValue == nil)
        #expect(ClipboardItem(text: "#FF5733", sourceBundleID: nil).previewed.isTruncated == false)
    }

    private func typedHistory() throws -> History {
        let history = try History()
        history.add(
            "just some prose", "https://apple.com", "hi@apple.com", "second.link.dev",
            "#FF5733", "rgb(0 255 0 / 0.5)")
        return history
    }

    private func landImage(in store: ClipboardStore, capture: UUID) throws {
        let blob = store.newImageBlobURL()
        try Data("captured image".utf8).write(to: blob)
        store.landImage(at: blob, sourceBundleID: nil, capture: capture)
    }

    private func texts(in store: ClipboardStore, filter: ClipboardFilter = .all) -> [String] {
        store.search("", filter: filter).compactMap(store.fullText(of:))
    }

    /// Past the preview, so only its stored text holds `tail`.
    private func longText(tail: String) -> String {
        String(repeating: "lorem ipsum ", count: 400) + tail
    }

    private func numberedEntries(count: Int) -> [ClipboardItem] {
        let now = Date()
        return (0..<count).map { textEntry("entry \($0)", at: now + Double($0 - count)) }
    }

    private func textEntry(_ text: String, at date: Date) -> ClipboardItem {
        ClipboardItem(
            id: UUID(), kind: .text, text: text, imagePath: nil, createdAt: date, sourceBundleID: nil)
    }

    private func writeDerivatives(for blob: URL) throws -> [URL] {
        try FileManager.default.createDirectory(
            at: ImageDerivative.folder(beside: blob), withIntermediateDirectories: true)
        let copies = ImageDerivative.all(of: blob).map(\.url)
        for copy in copies { try Data("copy".utf8).write(to: copy) }
        return copies
    }

    /// Behind the store's back, so a search that reads a long entry's whole text sees `replacement`.
    private func rewriteLongTexts(to replacement: String, in url: URL) throws {
        var handle: OpaquePointer?
        let opened = sqlite3_open(url.path, &handle)
        let db = try #require(handle)
        defer { sqlite3_close(db) }
        try #require(opened == SQLITE_OK)
        let sql = "UPDATE items SET text = '\(replacement)' WHERE length(CAST(text AS BLOB)) > 2048"
        try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        try #require(sqlite3_changes(db) == 1)
    }

    /// Another connection holding the write lock, as a sync merge or an import does.
    /// Unchecked: SQLite serializes a connection's calls, so a suite may release it from another task.
    private final class WriteLock: @unchecked Sendable {
        private let db: OpaquePointer

        init(_ url: URL) throws {
            var handle: OpaquePointer?
            let opened = sqlite3_open(url.path, &handle)
            db = try #require(handle)
            try #require(opened == SQLITE_OK)
            try #require(sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK)
        }

        deinit { sqlite3_close(db) }

        func release() throws {
            try #require(sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK)
        }
    }
}
