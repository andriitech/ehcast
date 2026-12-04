import Testing

@testable import Tinycast

@MainActor
struct AppleShortcutCoordinatorTests {
    private let read = ContinuousClock.now
    private let interval = AppleShortcutCoordinator.rereadInterval

    private func needsRead(
        lastRead: ContinuousClock.Instant?, leftEditor: ContinuousClock.Instant? = nil,
        editorIsFrontmost: Bool = false, after elapsed: Duration
    ) -> Bool {
        AppleShortcutCoordinator.needsRead(
            lastRead: lastRead, leftEditor: leftEditor, editorIsFrontmost: editorIsFrontmost,
            now: read + elapsed)
    }

    @Test func theFirstOpenAlwaysReads() {
        #expect(needsRead(lastRead: nil, after: .zero))
    }

    @Test func opensWithinTheIntervalReuseTheLastRead() {
        #expect(!needsRead(lastRead: read, after: .seconds(1)))
        #expect(!needsRead(lastRead: read, after: interval - .seconds(1)))
    }

    @Test func anOpenOnceTheIntervalHasPassedReadsAgain() {
        #expect(needsRead(lastRead: read, after: interval))
        #expect(needsRead(lastRead: read, after: interval * 3))
    }

    @Test func leavingShortcutsAfterTheLastReadMakesTheNextOpenRead() {
        #expect(needsRead(lastRead: read, leftEditor: read + .seconds(2), after: .seconds(3)))
    }

    @Test func leavingShortcutsBeforeTheLastReadChangesNothing() {
        #expect(!needsRead(lastRead: read, leftEditor: read - .seconds(2), after: .seconds(3)))
    }

    @Test func anOpenOverShortcutsAlwaysReads() {
        #expect(needsRead(lastRead: read, editorIsFrontmost: true, after: .seconds(1)))
    }
}
