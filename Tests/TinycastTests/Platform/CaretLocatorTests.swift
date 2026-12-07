import AppKit
import Testing

@testable import Tinycast

struct CaretLocatorTests {
    private static let primaryHeight: CGFloat = 900

    @Test func aCaretOnThePrimaryDisplayFlipsThroughItsHeight() {
        let rect = CaretLocator.appKitRect(
            fromAX: CGRect(x: 100, y: 200, width: 0, height: 18), primaryHeight: Self.primaryHeight)
        #expect(rect == CGRect(x: 100, y: 682, width: 0, height: 18))
    }

    @Test(arguments: [
        (CGRect(x: 300, y: -1000, width: 0, height: 20), CGRect(x: 300, y: 1880, width: 0, height: 20)),
        (CGRect(x: 300, y: 1200, width: 0, height: 20), CGRect(x: 300, y: -320, width: 0, height: 20)),
        (CGRect(x: -1800, y: 50, width: 0, height: 16), CGRect(x: -1800, y: 834, width: 0, height: 16)),
        (CGRect(x: 2000, y: -150, width: 0, height: 16), CGRect(x: 2000, y: 1034, width: 0, height: 16))
    ])
    func aSecondDisplayStillFlipsThroughThePrimaryHeight(_ axRect: CGRect, _ expected: CGRect) {
        #expect(CaretLocator.appKitRect(fromAX: axRect, primaryHeight: Self.primaryHeight) == expected)
    }

    @Test(arguments: [
        CGRect.zero, CGRect(x: 0, y: 0, width: 0, height: 18), CGRect(x: 120, y: 340, width: 8, height: 0),
        CGRect(x: 120, y: 340, width: 0, height: 0), .null, .infinite,
        CGRect(x: CGFloat.nan, y: 340, width: 0, height: 18),
        CGRect(x: 120, y: 340, width: CGFloat.infinity, height: 18)
    ])
    func aRectWithNothingToAnchorToIsNoCaret(_ rect: CGRect) {
        #expect(CaretLocator.caret(from: rect, afterCharacter: true) == nil)
        #expect(CaretLocator.caret(from: rect, afterCharacter: false) == nil)
    }

    @Test func theCaretSitsAfterTheMeasuredCharacter() {
        let caret = CaretLocator.caret(
            from: CGRect(x: 120, y: 340, width: 8, height: 18), afterCharacter: true)
        #expect(caret == CGRect(x: 128, y: 340, width: 0, height: 18))
    }

    @Test func aCollapsedRangeIsTheCaretItself() {
        let caret = CaretLocator.caret(
            from: CGRect(x: 120, y: 340, width: 0, height: 18), afterCharacter: false)
        #expect(caret == CGRect(x: 120, y: 340, width: 0, height: 18))
    }

    @Test func aFlippedRectIsReadStandardized() {
        let caret = CaretLocator.caret(
            from: CGRect(x: 128, y: 358, width: -8, height: -18), afterCharacter: true)
        #expect(caret == CGRect(x: 128, y: 340, width: 0, height: 18))
    }

    @Test(arguments: [
        (CFRange(location: 5, length: 0), NSRange(location: 4, length: 1), true),
        (CFRange(location: 3, length: 2), NSRange(location: 4, length: 1), true),
        (CFRange(location: 0, length: 1), NSRange(location: 0, length: 1), true),
        (CFRange(location: 0, length: 0), NSRange(location: 0, length: 0), false)
    ])
    func theProbeMeasuresTheCharacterBeforeTheCaret(
        _ selection: CFRange, _ range: NSRange, _ afterCharacter: Bool
    ) {
        let expected = CaretLocator.Probe(range: range, afterCharacter: afterCharacter)
        #expect(CaretLocator.probe(forSelection: selection) == expected)
    }

    @Test(arguments: [CFRange(location: -1, length: 0), CFRange(location: 2, length: -1)])
    func aNegativeSelectionHasNoProbe(_ selection: CFRange) {
        #expect(CaretLocator.probe(forSelection: selection) == nil)
    }

    @Test(arguments: [
        ("note ;fli", true), ("note ;FLI", true), (";fli", true), ("note ;flip", false),
        ("li", false)
    ])
    func aFieldMustEndInTheFragmentItWillLose(_ text: String, _ ends: Bool) {
        #expect(CaretLocator.text(text, endsWith: ";fli") == ends)
    }

    @Test func noTextOrNoFragmentIsNeverAMatch() {
        #expect(!CaretLocator.text(nil, endsWith: ";fli"))
        #expect(!CaretLocator.text("note", endsWith: ""))
    }

    @Test func theFragmentIsReadFromJustBeforeACollapsedCaret() throws {
        let range = try #require(CaretLocator.range(before: CFRange(location: 9, length: 0), length: 4))
        #expect(range.location == 5)
        #expect(range.length == 4)
    }

    @Test(arguments: [CFRange(location: 9, length: 2), CFRange(location: 3, length: 0)])
    func aSelectionOrTooShortATextHasNoFragment(_ selection: CFRange) {
        #expect(CaretLocator.range(before: selection, length: 4) == nil)
    }

    @MainActor
    @Test func anEditorOutsideAWindowHasNoCaret() {
        #expect(CaretLocator.caretRect(in: NSTextView()) == nil)
    }

    @MainActor
    @Test func anOwnEditorsCaretLiesInsideItsWindow() throws {
        let window = NSWindow(
            contentRect: CGRect(x: 400, y: 300, width: 320, height: 200), styleMask: [.borderless],
            backing: .buffered, defer: true)
        let editor = NSTextView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        window.contentView = editor
        editor.string = "hello ;dea"
        editor.setSelectedRange(NSRange(location: 10, length: 0))
        let caret = try #require(CaretLocator.caretRect(in: editor))
        #expect(caret.height > 0)
        #expect(window.frame.insetBy(dx: -1, dy: -1).contains(caret))
    }

    @Test func anAppThatShowsACaretIsNeverAskedToBuildARendererTree() {
        var enabled = 0
        let caret = CaretLocator.measured({ CGRect(x: 1, y: 2, width: 0, height: 3) }) {
            enabled += 1
        }
        #expect(caret == CGRect(x: 1, y: 2, width: 0, height: 3))
        #expect(enabled == 0)
    }

    @Test func anAppThatShowsNoCaretIsAskedForItsTreeOnceThenMeasuredAgain() {
        var enabled = 0
        var measures = 0
        let caret = CaretLocator.measured({ () -> CGRect? in
            measures += 1
            return enabled > 0 ? CGRect(x: 1, y: 2, width: 0, height: 3) : nil
        }, enablingRendererTree: { enabled += 1 })
        #expect(caret == CGRect(x: 1, y: 2, width: 0, height: 3))
        #expect(enabled == 1)
        #expect(measures == 2)
    }
}
