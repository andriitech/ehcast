import AppKit
import Testing

@testable import Tinycast

extension SnippetsTests {
    @MainActor
    final class FakeSuggestionKeyTap: SnippetSuggestionManager.KeyTap {
        var onCommand: ((SnippetSuggestionKeys.Command) -> Void)?
        private(set) var isStarted = false
        private(set) var armedGeneration: UInt64?
        private(set) var stops = 0
        var armSucceeds = true

        func start() -> Bool {
            isStarted = true
            return true
        }

        func stop() {
            isStarted = false
            armedGeneration = nil
            stops += 1
        }

        func arm(generation: UInt64) -> Bool {
            guard armSucceeds else {
                stop()
                return false
            }
            armedGeneration = generation
            return true
        }

        func disarm() { armedGeneration = nil }

        func press(_ intent: SnippetSuggestionKeys.Intent) {
            guard let armedGeneration else { return }
            onCommand?(SnippetSuggestionKeys.Command(intent: intent, generation: armedGeneration))
        }
    }

    @MainActor
    final class FakeSuggestionPresenter: SnippetSuggestionManager.Presenter {
        private(set) var rows: [SnippetSuggestionList.Row] = []
        private(set) var highlight = 0
        private(set) var isShowing = false
        private(set) var onPick: ((Int) -> Void)?
        private(set) var releases = 0
        var pointerIsInside = false

        func show(
            rows: [SnippetSuggestionList.Row], highlight: Int, caret: CGRect, metrics: InterfaceMetrics,
            onPick: @escaping (Int) -> Void
        ) {
            self.rows = rows
            self.highlight = highlight
            self.onPick = onPick
            isShowing = true
        }

        func hide() { isShowing = false }

        func release() {
            isShowing = false
            releases += 1
        }

        func contains(_ screenPoint: CGPoint) -> Bool { isShowing && pointerIsInside }
    }

    @MainActor
    final class SuggestionRecorder {
        struct Accepted: Equatable {
            let id: StoredSnippet.ID
            let fragment: String
        }

        var caret: CGRect? = CGRect(x: 100, y: 400, width: 0, height: 16)
        var clock = Date(timeIntervalSinceReferenceDate: 0)
        var pressedMouse: CGPoint?
        var deliverable = true
        var caretLookups = 0
        var fieldEndsInFragment = true
        var fieldChecks: [String] = []
        var heldFieldCheck: CheckedContinuation<Void, Never>?
        var holdsFieldCheck = false
        var accepted: [Accepted] = []
        var idleWaits: [CheckedContinuation<Void, Never>] = []

        func checkField(_ fragment: String) async -> Bool {
            fieldChecks.append(fragment)
            if holdsFieldCheck { await withCheckedContinuation { heldFieldCheck = $0 } }
            return fieldEndsInFragment
        }

        func elapseIdle() {
            let waits = idleWaits
            idleWaits = []
            for wait in waits { wait.resume() }
        }
    }

    @MainActor
    final class SuggestionHarness {
        let listener: SnippetKeywordListener
        let keyTap: FakeSuggestionKeyTap
        let presenter: FakeSuggestionPresenter
        let recorder: SuggestionRecorder
        let manager: SnippetSuggestionManager

        init(_ records: [StoredSnippet]) {
            let listener = SnippetKeywordListener(syntheticEventTag: 0, logsTapFailures: false)
            let keyTap = FakeSuggestionKeyTap()
            let presenter = FakeSuggestionPresenter()
            let recorder = SuggestionRecorder()
            self.listener = listener
            self.keyTap = keyTap
            self.presenter = presenter
            self.recorder = recorder
            manager = SnippetSuggestionManager(
                listener: listener,
                keyTap: keyTap,
                presenter: presenter,
                locateCaret: { _ in
                    recorder.caretLookups += 1
                    return recorder.caret.map {
                        SnippetSuggestionManager.Caret(rect: $0, endsWith: recorder.checkField)
                    }
                },
                currentTarget: { .external(NSRunningApplication.current) },
                canDeliver: { _ in recorder.deliverable },
                metrics: { .standard },
                pressedMouseLocation: { recorder.pressedMouse },
                now: { recorder.clock },
                sleep: { _ in await withCheckedContinuation { recorder.idleWaits.append($0) } },
                accept: { id, fragment, _ in
                    recorder.accepted.append(.init(id: id, fragment: fragment))
                })
            manager.update(records)
            manager.start()
        }

        /// The caret lookup is a task of its own, so a few turns let it land.
        func type(_ buffer: String) async {
            manager.bufferDidChange(buffer)
            await settle()
        }

        func settle() async {
            for _ in 0..<20 { await Task.yield() }
        }
    }

    static let suggestionLibrary = [
        record("/tmp/deal.md", "(•_•) ( •_•)>⌐■-■ (⌐■_■)", name: "Deal With It", keyword: ";dealwithit"),
        record("/tmp/flip.md", "(╯°□°)╯︵ ┻━┻", name: "Table Flip", keyword: ";tableflip"),
        record("/tmp/unflip.md", "┬─┬ノ( º _ ºノ)", name: "Table Unflip", keyword: ";unflip"),
        record("/tmp/tm.md", "™", name: "Trademark", keyword: ";tm")
    ]

    @Test func aListShowsOnlyFromThreeTypedCharactersAndIsArmedWithItsRows() async {
        let harness = SuggestionHarness(Self.suggestionLibrary)

        await harness.type(";de")
        #expect(!harness.presenter.isShowing)
        #expect(harness.recorder.caretLookups == 0)

        await harness.type(";dea")
        #expect(harness.presenter.isShowing)
        #expect(harness.presenter.rows.map(\.keyword) == [";dealwithit"])
        #expect(harness.keyTap.armedGeneration != nil)
        #expect(harness.keyTap.isStarted)
    }

    @Test func movingTheHighlightKeepsTheArmingAndTabAcceptsTheHighlightedRow() async throws {
        let harness = SuggestionHarness(Self.suggestionLibrary)
        await harness.type(";fli")
        let armed = harness.keyTap.armedGeneration
        #expect(harness.presenter.rows.count == 2)

        harness.keyTap.press(.moveDown)
        #expect(harness.presenter.highlight == 1)
        #expect(harness.keyTap.armedGeneration == armed)

        let expected = harness.presenter.rows[1].keyword
        harness.keyTap.press(.accept)
        await harness.settle()
        let record = try #require(Self.suggestionLibrary.first { $0.snippet.keyword == expected })
        #expect(harness.recorder.accepted == [.init(id: record.id, fragment: ";fli")])
        #expect(!harness.presenter.isShowing)
        #expect(harness.keyTap.armedGeneration == nil)
    }

    @Test func aCommandForRowsNoLongerShownIsDropped() async {
        let harness = SuggestionHarness(Self.suggestionLibrary)
        await harness.type(";fli")
        let stale = SnippetSuggestionKeys.Command(
            intent: .accept, generation: (harness.keyTap.armedGeneration ?? 0) &+ 99)

        harness.keyTap.onCommand?(stale)

        #expect(harness.recorder.accepted.isEmpty)
        #expect(harness.presenter.isShowing)
    }

    @Test func anAcceptIntoAFieldThatNoLongerEndsInTheFragmentIsDropped() async {
        let harness = SuggestionHarness(Self.suggestionLibrary)
        await harness.type(";fli")
        harness.recorder.fieldEndsInFragment = false

        harness.keyTap.press(.accept)
        await harness.settle()

        #expect(harness.recorder.fieldChecks == [";fli"])
        #expect(harness.recorder.accepted.isEmpty)
        #expect(!harness.presenter.isShowing)
        #expect(harness.keyTap.armedGeneration == nil)
    }

    @Test func aKeyTypedWhileTheFieldIsCheckedDropsTheAccept() async {
        let harness = SuggestionHarness(Self.suggestionLibrary)
        await harness.type(";fli")
        harness.recorder.holdsFieldCheck = true
        harness.keyTap.press(.accept)
        await harness.settle()

        await harness.type("x")
        harness.recorder.heldFieldCheck?.resume()
        await harness.settle()

        #expect(harness.recorder.fieldChecks == [";fli"])
        #expect(harness.recorder.accepted.isEmpty)
    }

    @Test func escClosesTheListUntilANewTrigger() async {
        let harness = SuggestionHarness(Self.suggestionLibrary)
        await harness.type(";fli")
        harness.keyTap.press(.dismiss)
        #expect(!harness.presenter.isShowing)

        await harness.type(";flip")
        #expect(!harness.presenter.isShowing)

        await harness.type(";flip ;fli")
        #expect(harness.presenter.isShowing)
    }

    @Test func anIdleGapReopensADismissedTrigger() async {
        let harness = SuggestionHarness(Self.suggestionLibrary)
        await harness.type(";fli")
        harness.keyTap.press(.dismiss)

        harness.recorder.clock += SnippetKeywordPolicy.timeout + 1
        await harness.type(";fli")

        #expect(harness.presenter.isShowing)
    }

    @Test func aListLeftAloneHidesAndDisarmsAfterTheIdleTimeout() async {
        let harness = SuggestionHarness(Self.suggestionLibrary)
        await harness.type(";dea")
        #expect(harness.presenter.isShowing)

        harness.recorder.elapseIdle()
        for _ in 0..<20 { await Task.yield() }

        #expect(!harness.presenter.isShowing)
        #expect(harness.keyTap.armedGeneration == nil)
    }

    @Test func aResetHidesTheListUnlessItIsAClickOnTheList() async {
        let harness = SuggestionHarness(Self.suggestionLibrary)
        await harness.type(";dea")
        harness.presenter.pointerIsInside = true

        await harness.type("")
        #expect(!harness.presenter.isShowing)

        await harness.type(";dea")
        harness.recorder.pressedMouse = .zero
        await harness.type("")
        #expect(harness.presenter.isShowing)

        harness.presenter.onPick?(0)
        await harness.settle()
        #expect(harness.recorder.accepted.map(\.fragment) == [";dea"])
    }

    @Test func aTargetDeliveryWouldRefuseGetsNoListAndNoTap() async {
        let harness = SuggestionHarness(Self.suggestionLibrary)
        harness.recorder.deliverable = false

        await harness.type(";dea")

        #expect(!harness.presenter.isShowing)
        #expect(harness.recorder.caretLookups == 0)
        #expect(!harness.keyTap.isStarted)
    }

    @Test func aTapThatCannotBeEnabledShowsNoListAndIsRebuiltForTheNextTrigger() async {
        let harness = SuggestionHarness(Self.suggestionLibrary)
        harness.keyTap.armSucceeds = false

        await harness.type(";dea")
        await harness.type(";deal")
        #expect(!harness.presenter.isShowing)
        #expect(!harness.keyTap.isStarted)
        #expect(harness.recorder.caretLookups == 1)

        harness.keyTap.armSucceeds = true
        await harness.type(";deal ;dea")
        #expect(harness.presenter.isShowing)
        #expect(harness.keyTap.isStarted)
    }

    @Test func aCaretThatCannotBeFoundShowsNothingAndIsAskedOnce() async {
        let harness = SuggestionHarness(Self.suggestionLibrary)
        harness.recorder.caret = nil

        await harness.type(";dea")
        await harness.type(";deal")
        for _ in 0..<10 { await Task.yield() }

        #expect(!harness.presenter.isShowing)
        #expect(harness.recorder.caretLookups == 1)
    }

    @Test func recordsArrivingWhileStoppedAreOfferedOnceSuggestionsStart() async {
        let harness = SuggestionHarness(Self.suggestionLibrary)
        harness.manager.stop()
        let added = Self.record("/tmp/wave.md", "👋", name: "Wave", keyword: ";wave")
        harness.manager.update(Self.suggestionLibrary + [added])

        harness.manager.start()
        await harness.type(";wav")

        #expect(harness.presenter.rows.map(\.keyword) == [";wave"])
    }

    @Test func stoppingTearsDownTheListTheTapAndTheListenerHook() async {
        let harness = SuggestionHarness(Self.suggestionLibrary)
        await harness.type(";dea")

        harness.manager.stop()

        #expect(!harness.presenter.isShowing)
        #expect(harness.keyTap.stops == 1)
        #expect(harness.presenter.releases == 1)
        #expect(harness.listener.onBufferChange == nil)
        await harness.type(";dea")
        #expect(!harness.presenter.isShowing)
    }
}
