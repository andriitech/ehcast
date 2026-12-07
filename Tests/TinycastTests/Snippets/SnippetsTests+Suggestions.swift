import Foundation
import Testing

@testable import Tinycast

extension SnippetsTests {
    typealias Suggestions = SnippetSuggestionPolicy.Suggestions

    @Test(arguments: ["", "hello", "hello world", "shrug", "so ", "btw"])
    func aBufferWithoutATriggerShowsNoList(_ buffer: String) {
        #expect(Self.suggestions(after: buffer) == nil)
    }

    @Test(arguments: ["abc;shr", "x;tab", "re:smi", "(;shr"])
    func aTriggerInsideAWordShowsNoList(_ buffer: String) {
        #expect(Self.suggestions(after: buffer) == nil)
    }

    @Test(arguments: [";", ";s", ";sh", "say ;sh", ":sm"])
    func fewerThanThreeCharactersAfterTheTriggerShowNoList(_ buffer: String) {
        #expect(Self.suggestions(after: buffer) == nil)
    }

    @Test(arguments: [";shr", "say ;shr", "line\n;shr", "tab\t;shr"])
    func threeCharactersAfterATriggerAtAWordStartRaiseTheList(_ buffer: String) throws {
        let suggestions = try #require(Self.suggestions(after: buffer))
        #expect(suggestions.fragment == ";shr")
        #expect(suggestions.rows.map(\.keyword) == [";shrug"])
        #expect(suggestions.highlight == 0)
    }

    @Test func theFragmentKeepsItsTypedCaseAndMatchesCaseInsensitively() throws {
        let suggestions = try #require(Self.suggestions(after: "SO ;SHR"))
        #expect(suggestions.fragment == ";SHR")
        #expect(suggestions.triggerOffset == 3)
        #expect(suggestions.rows.map(\.keyword) == [";shrug"])
    }

    @Test(arguments: [(";tmu", [";tmux"]), (";tra", nil), (";tmux", nil)])
    func aKeywordNoLongerThanTheFragmentIsNeverListed(_ buffer: String, _ expected: [String]?) {
        let library = [(";tm", "Trademark"), (";tmux", "Terminal"), (";pi", "Pi")]
        #expect(Self.keywords(Self.suggestions(after: buffer, in: library)) == expected)
    }

    @Test(arguments: [(";fli", [";flip", ";unflip", ";tableflip"]), (";flip", [";unflip", ";tableflip"])])
    func typedCharactersMatchInsideAKeywordAfterThePrefixMatches(_ buffer: String, _ expected: [String]) {
        #expect(Self.keywords(Self.suggestions(after: buffer)) == expected)
    }

    @Test func prefixMatchesRankByKeywordLengthThenNameBeforeSubstringAndNameMatches() {
        let library = [
            (";book", "Address book"), (";xadd", "Extra"), (";address", "Work address"),
            (";addr", "B home"), (";adds", "A ads")
        ]
        #expect(
            Self.keywords(Self.suggestions(after: ";add", in: library))
                == [";adds", ";addr", ";address", ";xadd", ";book"])
    }

    @Test(arguments: [(";wor", [";bwork", ";rwl1", ";sign"]), ("x ;log", [";rwl1"])])
    func aWordOfTheNameMatchesOnlyFromItsStart(_ buffer: String, _ expected: [String]) {
        let library = [
            (";sign", "Work signature"), (";netw", "Network"), (";bwork", "Other"), (";rwl1", "Re: work-log")
        ]
        #expect(Self.keywords(Self.suggestions(after: buffer, in: library)) == expected)
    }

    @Test func theListHoldsAtMostSixRows() {
        let library = (1...8).map { (";item\($0)", "Item \($0)") }
        #expect(Self.keywords(Self.suggestions(after: ";ite", in: library)) == (1...6).map { ";item\($0)" })
    }

    @Test func theBestSixRowsDoNotDependOnTheOrderTheLibraryArrivesIn() {
        let prefixMatches = (1...12).map { (";ite\($0)", "Item \($0)") }
        let substringMatches = (1...12).map { (";xite\($0)", "Other \($0)") }
        let otherTrigger = (1...12).map { (":ite\($0)", "Item \($0)") }
        let library = substringMatches + otherTrigger + prefixMatches.reversed()
        #expect(Self.keywords(Self.suggestions(after: ";ite", in: library)) == (1...6).map { ";ite\($0)" })
    }

    @Test(arguments: [";shr ", ";shr x", ";shr\n", ";shru\t"])
    func whitespaceAfterTheFragmentClosesTheList(_ buffer: String) {
        #expect(Self.suggestions(after: ";shr", buffer) == nil)
    }

    @Test(arguments: ["10:30", "meet at 10:30", "at 10:30pm", "see http://example.com", "http://", "https://smile"])
    func colonsInTimesAndLinksShowNoList(_ buffer: String) {
        #expect(Self.suggestions(after: buffer) == nil)
    }

    @Test func aColonAtAWordStartIsStillATrigger() {
        #expect(Self.keywords(Self.suggestions(after: "ok :smi")) == [":smile:", ":sweat_smile:"])
    }

    @Test(arguments: [(";not", nil), ("!not", ["!notes"])])
    func triggersComeOnlyFromTheLibrarysKeywords(_ buffer: String, _ expected: [String]?) {
        #expect(Self.keywords(Self.suggestions(after: buffer, in: [("!notes", "Meeting notes")])) == expected)
    }

    @Test(arguments: ["btw", "1abc"])
    func aKeywordStartingWithALetterOrDigitMakesNoTrigger(_ buffer: String) {
        #expect(Self.suggestions(after: buffer, in: [("btwx", "By the way"), ("1abcd", "Digits")]) == nil)
    }

    @Test func aDismissedTriggerStaysClosedWhileItIsInTheBuffer() throws {
        var policy = Self.suggestionPolicy(Self.starterPack)
        policy.update(buffer: "so ;shr")
        let shown = try #require(policy.suggestions)
        policy.dismiss(at: shown.triggerOffset)
        let closed = policy.suggestions

        let afterTyping = policy.update(buffer: "so ;shru")
        let afterSpace = policy.update(buffer: "so ;shru ")
        let afterDelete = policy.update(buffer: "so ;shru")
        #expect(closed == nil)
        #expect(afterTyping == nil)
        #expect(afterSpace == nil)
        #expect(afterDelete == nil)
    }

    @Test func aNewTriggerAfterADismissalRaisesTheList() throws {
        var policy = Self.suggestionPolicy(Self.starterPack)
        policy.update(buffer: "so ;shr")
        let shown = try #require(policy.suggestions)
        policy.dismiss(at: shown.triggerOffset)
        let next = policy.update(buffer: "so ;shr ;tab")
        #expect(Self.keywords(next) == [";tableflip"])
    }

    @Test func deletingTheDismissedTriggerLetsItReturn() throws {
        var policy = Self.suggestionPolicy(Self.starterPack)
        policy.update(buffer: "so ;shr")
        let shown = try #require(policy.suggestions)
        policy.dismiss(at: shown.triggerOffset)

        for buffer in ["so ;sh", "so ;s", "so ;", "so ", "so ;", "so ;s", "so ;sh"] {
            policy.update(buffer: buffer)
        }
        let retyped = policy.update(buffer: "so ;shr")
        #expect(Self.keywords(retyped) == [";shrug"])
    }

    @Test func anUnrelatedBufferIsANewTriggerEvenAtTheSamePosition() throws {
        var policy = Self.suggestionPolicy(Self.starterPack)
        policy.update(buffer: "so ;shr")
        let shown = try #require(policy.suggestions)
        policy.dismiss(at: shown.triggerOffset)
        policy.update(buffer: "go ;shr")
        let fresh = try #require(policy.suggestions)
        #expect(fresh.triggerOffset != shown.triggerOffset)
    }

    @Test func dismissingAnotherTriggerLeavesTheListOpen() throws {
        var policy = Self.suggestionPolicy(Self.starterPack)
        policy.update(buffer: "so ;shr")
        let shown = try #require(policy.suggestions)
        policy.dismiss(at: shown.triggerOffset + 1)
        let current = policy.suggestions
        #expect(current == shown)
    }

    @Test func theHighlightWrapsBothWays() {
        var policy = Self.suggestionPolicy(Self.starterPack)
        policy.update(buffer: ";fli")
        let up = policy.moveHighlight(.up)
        let down = policy.moveHighlight(.down)
        let downAgain = policy.moveHighlight(.down)

        #expect(up?.highlight == 2)
        #expect(down?.highlight == 0)
        #expect(downAgain?.highlight == 1)
        #expect(downAgain?.highlighted.keyword == ";unflip")
    }

    @Test func theHighlightFollowsItsRowAndFallsBackToTheFirst() throws {
        var policy = Self.suggestionPolicy(Self.starterPack)
        policy.update(buffer: ";fli")
        policy.moveHighlight(.up)
        let last = try #require(policy.suggestions)
        policy.update(buffer: ";flip")
        let narrowed = try #require(policy.suggestions)
        policy.update(candidates: Self.candidates(Self.starterPack.filter { $0.0 != ";tableflip" }))
        let reloaded = try #require(policy.suggestions)

        #expect(last.highlighted.keyword == ";tableflip")
        #expect(narrowed.highlighted.keyword == ";tableflip")
        #expect(narrowed.highlight == 1)
        #expect(reloaded.rows.map(\.keyword) == [";unflip"])
        #expect(reloaded.highlight == 0)
    }

    @Test func aLibraryReloadWithNoMatchesClosesTheList() {
        var policy = Self.suggestionPolicy(Self.starterPack)
        policy.update(buffer: ";shr")
        let reloaded = policy.update(candidates: [])
        let current = policy.suggestions
        #expect(reloaded == nil)
        #expect(current == nil)
    }

    @Test func theGenerationChangesWithEveryChangeAndOnlyThen() throws {
        var policy = Self.suggestionPolicy(Self.starterPack)
        policy.update(buffer: ";shr")
        let first = try #require(policy.suggestions)
        policy.update(buffer: ";shr")
        let repeated = try #require(policy.suggestions)
        policy.moveHighlight(.down)
        let unmoved = try #require(policy.suggestions)
        policy.update(buffer: ";shru")
        let extended = try #require(policy.suggestions)
        policy.update(buffer: ";shru ;fli")
        let list = try #require(policy.suggestions)
        policy.moveHighlight(.down)
        let moved = try #require(policy.suggestions)
        policy.update(buffer: ";shru ;fli ")
        policy.update(buffer: ";shru ;fli")
        let reopened = try #require(policy.suggestions)

        #expect(repeated.generation == first.generation)
        #expect(unmoved.generation == first.generation)
        #expect(extended.generation > first.generation)
        #expect(list.generation > extended.generation)
        #expect(moved.generation > list.generation)
        #expect(reopened.generation > moved.generation + 1)
    }

    @Test(arguments: [("👍🏽 ;shr", 2), ("cafe\u{301} ;shr", 5)])
    func emojiAndCombiningMarksBeforeTheTriggerCountAsOneCharacterEach(_ buffer: String, _ offset: Int) {
        #expect(Self.suggestions(after: buffer)?.triggerOffset == offset)
    }

    @Test(arguments: [(";🎉p", nil), (";🎉pa", [";🎉party"]), ("x ;cafe\u{301}", [";caf\u{E9}s"])])
    func typedCharactersAreCountedAsGraphemes(_ buffer: String, _ expected: [String]?) {
        let library = [(";🎉party", "Party"), (";caf\u{E9}s", "Cafés")]
        #expect(Self.keywords(Self.suggestions(after: buffer, in: library)) == expected)
    }

    @Test func aCombiningMarkOnTheTriggerMakesItAnotherCharacter() {
        #expect(Self.suggestions(after: ";\u{301}shr") == nil)
    }

    @Test func aTriggerKeepsItsOffsetWhileTheFullBufferDropsItsOldestCharacters() throws {
        let cap = SnippetKeywordPolicy.maximumBufferLength
        let full = String(repeating: "x", count: cap - 5) + " ;shr"
        var policy = Self.suggestionPolicy(Self.starterPack)
        policy.update(buffer: full)
        let shown = try #require(policy.suggestions)
        policy.update(buffer: String(full.dropFirst()) + "u")
        let shifted = try #require(policy.suggestions)

        #expect(shown.triggerOffset == cap - 4)
        #expect(shifted.triggerOffset == shown.triggerOffset)
        #expect(shifted.fragment == ";shru")
    }

    @Test func aDismissalSurvivesTheFullBufferDroppingItsOldestCharacters() throws {
        let full = String(repeating: "x", count: SnippetKeywordPolicy.maximumBufferLength - 5) + " ;shr"
        var policy = Self.suggestionPolicy(Self.starterPack)
        policy.update(buffer: full)
        let shown = try #require(policy.suggestions)
        policy.dismiss(at: shown.triggerOffset)
        let shifted = policy.update(buffer: String(full.dropFirst()) + "u")
        #expect(shifted == nil)
    }

    @Test func aCandidateComesFromAnEnabledRecordWithAKeyword() throws {
        let record = Self.record(
            "/tmp/hello.md", "\n  Hello {argument name=\"who\"}\nSecond", name: "Hello", keyword: "  ;hello ")
        let candidate = try #require(SnippetSuggestionPolicy.Candidate(record: record))
        #expect(
            candidate
                == .init(id: "/tmp/hello.md", name: "Hello", keyword: ";hello", preview: "Hello {argument name=\"who\"}"))
    }

    @Test(arguments: [(";off", false), (nil, true)])
    func aDisabledOrKeywordlessRecordIsNoCandidate(_ keyword: String?, _ enabled: Bool) {
        let record = Self.record("/tmp/none.md", "Body", keyword: keyword, enabled: enabled)
        #expect(SnippetSuggestionPolicy.Candidate(record: record) == nil)
    }

    private static let starterPack: [(String, String)] = [
        (";shrug", "Shrug"), (";tableflip", "Table flip"), (";unflip", "Unflip"), (";flip", "Flip"),
        (";email", "Email address"), (";tm", "Trademark"), (";pi", "Pi"), (":smile:", "Smile"),
        (":sweat_smile:", "Sweat smile")
    ]

    private static func candidates(_ library: [(String, String)]) -> [SnippetSuggestionPolicy.Candidate] {
        library.map { .init(id: $0.0, name: $0.1, keyword: $0.0, preview: "") }
    }

    private static func suggestionPolicy(_ library: [(String, String)]) -> SnippetSuggestionPolicy {
        SnippetSuggestionPolicy(candidates: candidates(library))
    }

    private static func suggestions(
        after buffers: String..., in library: [(String, String)] = starterPack
    ) -> Suggestions? {
        var policy = suggestionPolicy(library)
        var latest: Suggestions?
        for buffer in buffers { latest = policy.update(buffer: buffer) }
        return latest
    }

    private static func keywords(_ suggestions: Suggestions?) -> [String]? {
        suggestions?.rows.map(\.keyword)
    }
}
