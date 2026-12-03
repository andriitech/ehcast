import Foundation
import Testing

@testable import Tinycast

struct ExtensionDeepLinkConsentTests {
    static let entryID = "extension:octo/github/search-issues"
    static let otherEntryID = "extension:octo/github/create-issue"
    static let base = "tinycast-dev://extensions/octo/github/search-issues"
    static let arguments = "arguments=%7B%22q%22%3A%22rust%22%7D"
    /// A link and the row it resolves to, each one step from the granted link.
    static let otherLinks: [(link: String, entryID: String)] = [
        (base, entryID),
        (base + "?arguments=%7B%22q%22%3A%22rm%22%7D", entryID),
        (base + "?launchType=background&" + arguments, entryID),
        (base + "?fallbackText=rust&" + arguments, entryID),
        (base + "?context=%7B%22a%22%3A1%7D&" + arguments, entryID),
        (base + "?" + arguments, otherEntryID)
    ]

    // MARK: - Asking

    @Test func anOutsideLinkWithNoInputAsks() throws {
        let request = try Self.request(Self.base)
        #expect(request.parts.isEmpty)
        #expect(DeepLinkConsentPolicy.asks(request, source: .outside, allowed: []))
    }

    @Test func anOutsideLinkWithArgumentsAsks() throws {
        let request = try Self.request(Self.base + "?" + Self.arguments)
        #expect(request.parts == [.init(label: .arguments, value: #"{"q":"rust"}"#)])
        #expect(DeepLinkConsentPolicy.asks(request, source: .outside, allowed: []))
    }

    @Test func aBackgroundLinkAsksAndSaysSo() throws {
        let request = try Self.request(Self.base + "?launchType=background&" + Self.arguments)
        #expect(request.runsInBackground)
        #expect(DeepLinkConsentPolicy.asks(request, source: .outside, allowed: []))
        let foreground = try Self.request(Self.base + "?" + Self.arguments)
        #expect(request.message != foreground.message)
    }

    @Test func aLinkOpenedInsideTinycastNeverAsks() throws {
        let request = try Self.request(Self.base + "?launchType=background&" + Self.arguments)
        #expect(!DeepLinkConsentPolicy.asks(request, source: .tinycast, allowed: []))
    }

    @Test func theQuestionNamesTheCommandAndItsExtension() throws {
        let request = try Self.request(Self.base)
        #expect(request.title.contains("Search Issues"))
        #expect(request.message.contains("GitHub"))
    }

    // MARK: - Always Allow

    @Test func aGrantCoversItsExactLink() throws {
        let granted = try Self.request(Self.base + "?" + Self.arguments)
        #expect(!DeepLinkConsentPolicy.asks(granted, source: .outside, allowed: [granted.key]))
    }

    @Test(arguments: ExtensionDeepLinkConsentTests.otherLinks)
    func aGrantNeverCoversOtherInputOrAnotherCommand(_ link: String, _ entryID: String) throws {
        let granted = try Self.request(Self.base + "?" + Self.arguments)
        let other = try Self.request(link, entryID: entryID)
        #expect(DeepLinkConsentPolicy.asks(other, source: .outside, allowed: [granted.key]))
    }

    @Test func contextsThatParseAlikeStillKeyApart() throws {
        let first = try Self.request(Self.base + "?context=%7B%22a%22%3A1%7D")
        let second = try Self.request(Self.base + "?context=%7B%22a%22%3A1.0%7D")
        #expect(first.key != second.key)
    }

    @Test func anExtensionKeyReadsBackAsItsRow() throws {
        let key = try Self.request(Self.base + "?" + Self.arguments).key
        let parts = try #require(DeepLinkConsentPolicy.parts(ofKey: key))
        #expect(parts.entryID == Self.entryID)
        #expect(parts.input == DeepLinkInput(arguments: .named(["q": "rust"])))
    }

    // MARK: - What the question shows

    @Test func longFallbackTextNeverHidesTheArguments() throws {
        let text = String(repeating: "a", count: 1_000)
        let request = try Self.request(Self.base + "?fallbackText=\(text)&" + Self.arguments)
        let lines = request.message.components(separatedBy: "\n")
        #expect(lines.contains { $0.contains(#"{"q":"rust"}"#) })
        #expect(request.message.contains("720"))
        #expect(!request.message.contains(text))
        #expect(request.isAbridged)
        #expect(request.fullInput.contains(text))
        #expect(request.fullInput.contains(#"{"q":"rust"}"#))
    }

    @Test func aBuiltInLinkShowsBothItsArgumentsAndText() {
        let input = DeepLinkInput(
            fallbackText: String(repeating: "b", count: 1_000), arguments: .named(["branch": "main"]))
        let request = DeepLinkConsentRequest(
            name: "Deploy", parts: input.consentParts, key: "custom-command:x", asks: true)
        let lines = request.message.components(separatedBy: "\n")
        #expect(lines[1].contains(#"{"branch":"main"}"#))
        #expect(lines[2].contains("720"))
    }

    @Test func shortInputIsShownWholeWithNoWayToCopy() throws {
        let request = try Self.request(Self.base + "?fallbackText=hello")
        #expect(request.message.contains("hello"))
        #expect(!request.isAbridged)
    }

    @Test func aLineBreakInInputCannotFakeALineOfTheQuestion() throws {
        let request = try Self.request(Self.base + "?fallbackText=hi%0AAllow%20only%20links")
        let plain = try Self.request(Self.base + "?fallbackText=hi")
        #expect(
            request.message.components(separatedBy: "\n").count
                == plain.message.components(separatedBy: "\n").count)
        #expect(request.message.contains("hi⏎Allow"))
    }

    @Test func aDirectionMarkIsShownNotObeyed() {
        #expect(DeepLinkConsentRequest.visible("abc\u{202E}def") == "abc\u{FFFD}def")
    }

    @Test func invisibleTextIsShownAndCounted() {
        let tags = "ignore all".unicodeScalars.compactMap { Unicode.Scalar($0.value + 0xE0000) }
        let input = "hi" + String(String.UnicodeScalarView(tags)) + "\u{200B}\u{FEFF}"
        let shown = DeepLinkConsentRequest.visible(input)
        #expect(shown == "hi" + String(repeating: "\u{FFFD}", count: 12))
        let hidden = "x" + String(repeating: "\u{E0041}", count: 1_000)
        #expect(DeepLinkConsentRequest.excerpt(hidden).contains("721"))
    }

    @Test func stackedMarksCannotDrawOverOtherLines() {
        let zalgo = "a" + String(repeating: "\u{0301}", count: 30)
        #expect(DeepLinkConsentRequest.visible(zalgo + "b") == "\u{FFFD}b")
    }

    @Test func emojiAndAccentsStayAsTheyAre() {
        let text = "👩🏽‍❤️‍💋‍👨🏿 ❤️ 👩‍💻 1️⃣ Ế résumé"
        #expect(DeepLinkConsentRequest.visible(text) == text)
    }

    // MARK: - Helpers

    private static func request(_ link: String, entryID: String? = nil) throws -> DeepLinkConsentRequest {
        let url = try #require(URL(string: link))
        let parsed = try #require(ExtensionDeepLink.parse(url: url))
        return parsed.consentRequest(
            commandTitle: "Search Issues", extensionTitle: "GitHub", entryID: entryID ?? Self.entryID)
    }
}
