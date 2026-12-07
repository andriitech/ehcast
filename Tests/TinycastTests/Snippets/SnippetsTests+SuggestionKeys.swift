import Carbon.HIToolbox
import CoreGraphics
import Testing

@testable import Tinycast

extension SnippetsTests {
    struct SuggestionKey: CustomTestStringConvertible, Sendable {
        let testDescription: String
        let keyCode: Int
        let intent: SnippetSuggestionKeys.Intent
    }

    nonisolated static let suggestionKeys = [
        SuggestionKey(testDescription: "↑", keyCode: kVK_UpArrow, intent: .moveUp),
        SuggestionKey(testDescription: "↓", keyCode: kVK_DownArrow, intent: .moveDown),
        SuggestionKey(testDescription: "Tab", keyCode: kVK_Tab, intent: .accept),
        SuggestionKey(testDescription: "Return", keyCode: kVK_Return, intent: .accept),
        SuggestionKey(testDescription: "keypad Enter", keyCode: kVK_ANSI_KeypadEnter, intent: .accept),
        SuggestionKey(testDescription: "Esc", keyCode: kVK_Escape, intent: .dismiss)
    ]

    nonisolated static let heldModifiers: [CGEventFlags] = [
        .maskCommand, .maskControl, .maskAlternate, .maskShift
    ]

    @Test(arguments: suggestionKeys)
    func anArmedListTakesEachListedKeyWithTheGenerationItSaw(_ key: SuggestionKey) {
        var keys = SnippetSuggestionKeys()
        keys.arm(generation: 7)
        #expect(keys.decide(key.keyCode) == .swallow(.init(intent: key.intent, generation: 7)))
    }

    @Test(arguments: suggestionKeys)
    func aDisarmedTapPassesEveryListedKey(_ key: SuggestionKey) {
        var keys = SnippetSuggestionKeys()
        #expect(keys.decide(key.keyCode) == .pass)
        #expect(keys.decide(key.keyCode, isKeyDown: false) == .pass)
        #expect(!keys.needsEvents)
    }

    @Test(arguments: [CGEventFlags.maskSecondaryFn, .maskNumericPad, .maskAlphaShift])
    func flagsThatAreNotHeldModifiersStillCountAsABareKey(_ flags: CGEventFlags) {
        var keys = SnippetSuggestionKeys()
        keys.arm(generation: 1)
        #expect(keys.decide(kVK_DownArrow, flags: flags) == .swallow(.init(intent: .moveDown, generation: 1)))
    }

    @Test(arguments: heldModifiers)
    func aHeldModifierPassesTheKeyAndDisarms(_ modifier: CGEventFlags) {
        var keys = SnippetSuggestionKeys()
        keys.arm(generation: 1)
        #expect(SnippetSuggestionKeys.intent(keyCode: Int64(kVK_Tab), flags: modifier) == nil)
        #expect(keys.decide(kVK_Tab, flags: modifier) == .disarmAndPass)
        #expect(!keys.isArmed)
        #expect(keys.decide(kVK_Tab) == .pass, "the plain key that follows reaches the app")
    }

    @Test(arguments: [kVK_ANSI_A, kVK_Space, kVK_Delete, kVK_LeftArrow, kVK_RightArrow, kVK_ForwardDelete])
    func anyOtherKeyDownDisarmsBeforeItPasses(_ keyCode: Int) {
        var keys = SnippetSuggestionKeys()
        keys.arm(generation: 3)
        #expect(keys.decide(keyCode) == .disarmAndPass)
        #expect(!keys.isArmed)
        #expect(!keys.needsEvents)
    }

    @Test func aTabRightBehindACharacterCannotAcceptTheRowsItMadeStale() {
        var keys = SnippetSuggestionKeys()
        keys.arm(generation: 3)
        #expect(keys.decide(kVK_ANSI_E) == .disarmAndPass)
        #expect(keys.decide(kVK_Tab) == .pass)
    }

    @Test(arguments: [true, false])
    func ehcastsOwnSyntheticEventsAlwaysPassAndLeaveTheArmingAlone(_ isKeyDown: Bool) {
        var keys = SnippetSuggestionKeys()
        keys.arm(generation: 2)
        #expect(keys.decide(kVK_Tab, isKeyDown: isKeyDown, isSynthetic: true) == .pass)
        #expect(keys.decide(kVK_ANSI_V, isKeyDown: isKeyDown, isSynthetic: true) == .pass)
        #expect(keys.armedGeneration == 2)
    }

    @Test func aSyntheticKeyUpDoesNotEndATakenPress() {
        var keys = SnippetSuggestionKeys()
        keys.arm(generation: 2)
        _ = keys.decide(kVK_DownArrow)
        #expect(keys.decide(kVK_DownArrow, isKeyDown: false, isSynthetic: true) == .pass)
        #expect(keys.decide(kVK_DownArrow, isKeyDown: false) == .swallow(nil))
    }

    @Test(arguments: suggestionKeys)
    func theKeyUpOfATakenKeyIsTakenEvenAfterDisarming(_ key: SuggestionKey) {
        var keys = SnippetSuggestionKeys()
        keys.arm(generation: 4)
        _ = keys.decide(key.keyCode)
        keys.disarm()
        #expect(keys.needsEvents, "the tap stays on until the taken key is released")
        #expect(keys.decide(key.keyCode, isKeyDown: false) == .swallow(nil))
        #expect(!keys.needsEvents)
        #expect(keys.decide(key.keyCode, isKeyDown: false) == .pass, "only one keyUp per taken keyDown")
    }

    @Test func aKeyUpWhoseKeyDownPassedIsNotTaken() {
        var keys = SnippetSuggestionKeys()
        _ = keys.decide(kVK_Tab)
        keys.arm(generation: 1)
        #expect(keys.decide(kVK_Tab, isKeyDown: false) == .pass)
        #expect(keys.decide(kVK_ANSI_A, isKeyDown: false) == .pass)
    }

    @Test(arguments: [kVK_Tab, kVK_Return, kVK_Escape])
    func acceptOrDismissDisarmsSoASecondPressReachesTheApp(_ keyCode: Int) {
        var keys = SnippetSuggestionKeys()
        keys.arm(generation: 5)
        #expect(keys.decide(keyCode) != .pass)
        #expect(!keys.isArmed)
        #expect(keys.decide(keyCode, isKeyDown: false) == .swallow(nil))
        #expect(keys.decide(keyCode) == .pass)
    }

    @Test func movesRepeatWhileHeldAndEachRepeatCarriesTheGeneration() {
        var keys = SnippetSuggestionKeys()
        keys.arm(generation: 6)
        let move = SnippetSuggestionKeys.Decision.swallow(.init(intent: .moveDown, generation: 6))
        #expect(keys.decide(kVK_DownArrow) == move)
        #expect(keys.decide(kVK_DownArrow) == move)
        #expect(keys.decide(kVK_DownArrow, isKeyDown: false) == .swallow(nil))
    }

    @Test(arguments: [kVK_Tab, kVK_Escape])
    func anAutorepeatOfATakenAcceptOrDismissIsTakenSilently(_ keyCode: Int) {
        var keys = SnippetSuggestionKeys()
        keys.arm(generation: 5)
        _ = keys.decide(keyCode)
        #expect(keys.decide(keyCode) == .swallow(nil), "disarmed, but the press is still ours")
        keys.arm(generation: 6)
        #expect(keys.decide(keyCode) == .swallow(nil), "rearmed, the held key does not accept again")
    }

    @Test func aKeyTypedWhileATakenAcceptIsHeldLeavesItsKeyUpTaken() {
        var keys = SnippetSuggestionKeys()
        keys.arm(generation: 1)
        _ = keys.decide(kVK_Tab)
        #expect(keys.decide(kVK_ANSI_A) == .pass)
        #expect(keys.decide(kVK_ANSI_A, isKeyDown: false) == .pass)
        #expect(keys.decide(kVK_Tab, isKeyDown: false) == .swallow(nil))
        #expect(!keys.needsEvents)
    }

    @Test func aKeyTypedWhileAMoveIsHeldDisarmsButLeavesTheMoveHeld() {
        var keys = SnippetSuggestionKeys()
        keys.arm(generation: 1)
        _ = keys.decide(kVK_DownArrow)
        #expect(keys.decide(kVK_ANSI_A) == .disarmAndPass)
        #expect(keys.decide(kVK_DownArrow) == .swallow(nil), "its autorepeat stays ours")
        #expect(keys.decide(kVK_DownArrow, isKeyDown: false) == .swallow(nil))
    }

    @Test(arguments: heldModifiers)
    func aHeldKeysRepeatUnderANewModifierIsStillTaken(_ flags: CGEventFlags) {
        var keys = SnippetSuggestionKeys()
        keys.arm(generation: 1)
        _ = keys.decide(kVK_Tab)
        #expect(keys.decide(kVK_Tab, flags: flags) == .swallow(nil))
        keys.arm(generation: 2)
        #expect(keys.decide(kVK_Tab, flags: flags) == .swallow(nil))
        #expect(keys.isArmed)
    }

    @Test func forgettingHeldKeysAfterATimeoutLeavesOnlyTheArming() {
        var keys = SnippetSuggestionKeys()
        keys.arm(generation: 1)
        _ = keys.decide(kVK_DownArrow)
        keys.forgetHeldKeys()
        #expect(keys.isArmed)
        #expect(keys.decide(kVK_DownArrow, isKeyDown: false) == .pass)
        keys.disarm()
        #expect(!keys.needsEvents, "a disarmed tap with nothing held is switched off")
    }

    @Test func aCommandQueuedBeforeRearmingCarriesTheStaleGeneration() {
        var keys = SnippetSuggestionKeys()
        keys.arm(generation: 8)
        let queued = keys.decide(kVK_UpArrow)
        keys.arm(generation: 9)
        let current = keys.decide(kVK_UpArrow)
        #expect(queued == .swallow(.init(intent: .moveUp, generation: 8)))
        #expect(current == .swallow(.init(intent: .moveUp, generation: 9)))
    }
}

extension SnippetSuggestionKeys {
    fileprivate mutating func decide(
        _ keyCode: Int, flags: CGEventFlags = [], isKeyDown: Bool = true, isSynthetic: Bool = false
    ) -> Decision {
        decide(keyCode: Int64(keyCode), flags: flags, isKeyDown: isKeyDown, isSynthetic: isSynthetic)
    }
}
