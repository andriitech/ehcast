import AppKit
import SwiftUI
import Testing

@testable import Tinycast

extension SnippetsTests {
    private static let gap: CGFloat = 4
    private static let panel = CGSize(width: 276, height: 200)
    private static let desktop = CGRect(x: 0, y: 0, width: 1440, height: 875)

    private static func caret(x: CGFloat, y: CGFloat, height: CGFloat = 18) -> CGRect {
        CGRect(x: x, y: y, width: 2, height: height)
    }

    private static func origin(
        _ caret: CGRect, panel: CGSize = panel, in visibleFrame: CGRect = desktop
    ) -> CGPoint {
        SnippetSuggestionPlacement.origin(
            caret: caret, panel: panel, visibleFrame: visibleFrame, gap: gap)
    }

    @Test func suggestionListHangsBelowTheCaretLineAtTheCaret() {
        #expect(Self.origin(Self.caret(x: 500, y: 500)) == CGPoint(x: 500, y: 296))
    }

    @Test func suggestionListFlipsAboveWhenBelowIsShort() {
        #expect(Self.origin(Self.caret(x: 500, y: 100)) == CGPoint(x: 500, y: 122))
    }

    @Test(arguments: [
        (CGRect(x: 1400, y: 500, width: 2, height: 18), CGPoint(x: 1164, y: 296)),
        (CGRect(x: 40, y: 500, width: 2, height: 18), CGPoint(x: 80, y: 296))
    ])
    func suggestionListStaysInsideTheHorizontalEdges(_ caret: CGRect, _ expected: CGPoint) {
        let besideDock = CGRect(x: 80, y: 0, width: 1360, height: 875)
        #expect(Self.origin(caret, in: besideDock) == expected)
    }

    @Test(arguments: [
        (CGRect(x: 500, y: 150, width: 2, height: 18), CGPoint(x: 500, y: 0)),
        (CGRect(x: 500, y: 100, width: 2, height: 18), CGPoint(x: 500, y: 20))
    ])
    func suggestionListStaysInsideTheVerticalEdgesWhenNeitherSideFits(
        _ caret: CGRect, _ expected: CGPoint
    ) {
        let short = CGRect(x: 0, y: 0, width: 1440, height: 300)
        let tall = CGSize(width: 276, height: 280)
        #expect(Self.origin(caret, panel: tall, in: short) == expected)
    }

    @Test func suggestionListWiderAndTallerThanTheScreenKeepsItsLeadingTopCorner() {
        let small = CGRect(x: 100, y: 50, width: 200, height: 150)
        #expect(Self.origin(Self.caret(x: 150, y: 120), in: small) == CGPoint(x: 100, y: 0))
    }

    @Test func suggestionListClearsACaretTallerThanTheGap() {
        let tall = Self.caret(x: 300, y: 400, height: 40)
        let below = Self.origin(tall)
        #expect(below.y + Self.panel.height == tall.minY - Self.gap)

        let low = Self.caret(x: 300, y: 60, height: 40)
        #expect(Self.origin(low).y == low.maxY + Self.gap)
    }

    @Test func suggestionListPlacesOnASecondaryScreenWithANegativeOrigin() throws {
        let main = SnippetSuggestionPlacement.Screen(
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875))
        let secondary = SnippetSuggestionPlacement.Screen(
            frame: CGRect(x: -1920, y: -200, width: 1920, height: 1080),
            visibleFrame: CGRect(x: -1920, y: -200, width: 1920, height: 1055))
        let caret = Self.caret(x: -10, y: -150)

        let visibleFrame = try #require(
            SnippetSuggestionPlacement.visibleFrame(for: caret, screens: [main, secondary]))
        #expect(visibleFrame == secondary.visibleFrame)
        #expect(Self.origin(caret, in: visibleFrame) == CGPoint(x: -276, y: -128))
    }

    @Test func suggestionListFallsBackToTheNearestScreenForACaretInAGap() {
        let left = SnippetSuggestionPlacement.Screen(
            frame: CGRect(x: -1000, y: 0, width: 1000, height: 800),
            visibleFrame: CGRect(x: -1000, y: 0, width: 1000, height: 780))
        let right = SnippetSuggestionPlacement.Screen(
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875))
        let caret = Self.caret(x: -400, y: 820)

        let nearest = SnippetSuggestionPlacement.visibleFrame(for: caret, screens: [right, left])
        #expect(nearest == left.visibleFrame)
        #expect(SnippetSuggestionPlacement.visibleFrame(for: caret, screens: []) == nil)
    }

    @Test(arguments: [
        ("😀", true), ("👩‍👩‍👧", true), ("→", true), ("¯\\_(ツ)_/¯", true),
        ("(╯°□°)╯︵ ┻━┻", true), ("Hello", false), ("Привет", false), ("10:30", false),
        ("OK 👍", false), ("", false)
    ])
    func suggestionRowShowsAShortRunOfMarksAsAGlyph(_ preview: String, _ isGlyph: Bool) {
        let row = SnippetSuggestionList.Row(preview: preview, name: "Name", keyword: ";key")
        #expect(row.isGlyph == isGlyph)
    }

    @Test(arguments: InterfaceSize.allCases)
    func suggestionListSizeIsTheSizeItLaysOutAt(_ interfaceSize: InterfaceSize) {
        let metrics = interfaceSize.metrics
        let kinds = [
            SnippetSuggestionList.Row(preview: "(╯°□°)╯︵ ┻━┻", name: "Table Flip", keyword: ";tableflip"),
            SnippetSuggestionList.Row(preview: "Kind regards,", name: "Sign-off", keyword: ";regards"),
            SnippetSuggestionList.Row(preview: "", name: "Blank", keyword: ";blank")
        ]
        let unbounded = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        for count in 1...SnippetSuggestionPolicy.maximumRows {
            let rows = (0..<count).map { kinds[$0 % kinds.count] }
            let list = SnippetSuggestionList(rows: rows, highlight: 0, metrics: metrics) { _ in }
            let laidOut = NSHostingController(rootView: list).sizeThatFits(in: unbounded)
            #expect(SnippetSuggestionList.size(rowCount: count, metrics: metrics) == laidOut)
        }
    }
}
