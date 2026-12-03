import Foundation
import Testing

@testable import Tinycast

struct ExtensionDeepLinkConsentTests {
    static let entryID = "extension:octo/github/search-issues"
    static let otherEntryID = "extension:octo/github/create-issue"
    static let base = "tinycast-dev://extensions/octo/github/search-issues"
    static let arguments = "arguments=%7B%22q%22%3A%22rust%22%7D"
    static let hardened = "tinycast-hardened://extensions/octo/github/search-issues"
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
        #expect(request.message(from: .outside) != foreground.message(from: .outside))
    }

    @Test func aLinkAQuicklinkOpensAsksAsOneFromOutside() throws {
        let request = try Self.request(Self.base + "?launchType=background&" + Self.arguments)
        #expect(DeepLinkConsentPolicy.asks(request, source: .quicklink, allowed: []))
        #expect(DeepLinkConsentPolicy.asks(request, source: .quicklink, allowed: [request.key]))
        let granted = DeepLinkConsentPolicy.grantKey(request.key, from: .quicklink)
        #expect(!DeepLinkConsentPolicy.asks(request, source: .quicklink, allowed: [granted]))
        #expect(DeepLinkConsentPolicy.asks(request, source: .outside, allowed: [granted]))
    }

    @Test func anExtensionLinkFromAQuicklinkAsksInQuicklinkWords() throws {
        let message = try Self.request(Self.base + "?" + Self.arguments).message(from: .quicklink)
        #expect(message.hasPrefix("A quicklink asked Tinycast to run this with:\n"))
        #expect(message.contains("GitHub"))
        #expect(!message.contains("web page"))
    }

    @Test func theQuestionNamesTheCommandAndItsExtension() throws {
        let request = try Self.request(Self.base)
        #expect(request.title.contains("Search Issues"))
        #expect(request.message(from: .outside).contains("GitHub"))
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

    @Test func aGrantListsItsLaunchType() throws {
        let background = try Self.request(Self.base + "?launchType=background&" + Self.arguments).key
        let foreground = try Self.request(Self.base + "?" + Self.arguments).key
        let backgroundGrant = try #require(DeepLinkConsentPolicy.extensionGrant(ofKey: background))
        let foregroundGrant = try #require(DeepLinkConsentPolicy.extensionGrant(ofKey: foreground))
        #expect(backgroundGrant.entryID == Self.entryID)
        #expect(backgroundGrant.details == ["Runs in the background", #"Arguments: {"q":"rust"}"#])
        #expect(foregroundGrant.details == ["Runs in the foreground", #"Arguments: {"q":"rust"}"#])
    }

    @Test func aGrantWithANestedContextListsItAsSpelled() throws {
        let context = #"{"a":{"b":[1,2]}}"#
        let encoded = try #require(context.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        let key = try Self.request(Self.base + "?fallbackText=hi&context=" + encoded).key
        let grant = try #require(DeepLinkConsentPolicy.extensionGrant(ofKey: key))
        #expect(grant.details == ["Runs in the foreground", "Text: hi", "Context: " + context])
    }

    @Test func aGrantsLaunchTypeLeadsSoALongInputCannotHideIt() throws {
        let context = #"{"x":"· Runs in the foreground"}"# + String(repeating: " ", count: 1_000)
        let encoded = try #require(context.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        let key = try Self.request(Self.base + "?launchType=background&fallbackText=&context=" + encoded).key
        let grant = try #require(DeepLinkConsentPolicy.extensionGrant(ofKey: key))
        #expect(grant.details.first == "Runs in the background")
        #expect(grant.details.count == 2)
        #expect(grant.details[1].count < 400)
    }

    @Test(arguments: ["system-action:lock-screen", "search?fallbackText=hi", "window-size"])
    func aBuiltInKeyIsNoExtensionGrant(_ key: String) {
        #expect(DeepLinkConsentPolicy.extensionGrant(ofKey: key) == nil)
    }

    // MARK: - Channel schemes

    @Test(arguments: ["tinycast-hardened", "tinycast", "tinycast-dev"])
    func theChannelsOwnSchemeRoutesItsCommandLinks(_ scheme: String) throws {
        let link = "\(scheme)://extensions/octo/github/search-issues?" + Self.arguments
        let url = try #require(URL(string: link))
        let parsed = try #require(ExtensionDeepLink.parse(url: url, scheme: scheme))
        #expect(parsed.extensionCandidates == ["octo/github", "github"])
        #expect(parsed.commandName == "search-issues")
        #expect(parsed.arguments == ["q": "rust"])
    }

    @Test func aCustomSchemeLinkStillAsks() throws {
        let link = Self.hardened + "?launchType=background&" + Self.arguments
        let request = try Self.request(link, scheme: "tinycast-hardened")
        #expect(request.runsInBackground)
        #expect(DeepLinkConsentPolicy.asks(request, source: .outside, allowed: []))
        let bare = try Self.request(Self.hardened, scheme: "tinycast-hardened")
        #expect(DeepLinkConsentPolicy.asks(bare, source: .outside, allowed: []))
    }

    @Test func aCustomSchemeIsMatchedWhateverItsCase() throws {
        let url = try #require(URL(string: "Tinycast-Hardened://extensions/octo/github/search-issues"))
        #expect(ExtensionDeepLink.claims(url, scheme: "tinycast-hardened"))
    }

    @Test(arguments: [
        ("tinycast://extensions/octo/github/search-issues", "tinycast-hardened"),
        ("tinycast-dev://extensions/octo/github/search-issues", "tinycast-hardened"),
        ("tinycast-dev://extensions/octo/github/search-issues", "tinycast"),
        ("tinycast-hardened://extensions/octo/github/search-issues", "tinycast")
    ])
    func anotherChannelsSchemeIsNeverClaimed(_ link: String, _ scheme: String) throws {
        let url = try #require(URL(string: link))
        #expect(!ExtensionDeepLink.claims(url, scheme: scheme))
        #expect(ExtensionDeepLink.route(url: url, scheme: scheme) == nil)
    }

    @Test(arguments: [
        "raycast://extensions/octo/github/search-issues",
        "com.raycast:/extensions/octo/github/search-issues",
        "raycastinternal://extensions/octo/github/search-issues"
    ])
    func raycastSchemesRouteOnACustomChannel(_ link: String) throws {
        let request = try Self.request(link, scheme: "tinycast-hardened")
        #expect(DeepLinkConsentPolicy.asks(request, source: .outside, allowed: []))
    }

    @Test func aCopiedLinkReadsBackInACustomScheme() throws {
        let url = try #require(
            ExtensionDeepLink.url(
                extensionName: "octo/github", commandName: "search-issues", arguments: ["q": "rust"],
                scheme: "tinycast-hardened"))
        #expect(url.scheme == "tinycast-hardened")
        let link = try #require(ExtensionDeepLink.parse(url: url, scheme: "tinycast-hardened"))
        #expect(link.extensionCandidates == ["octo/github", "github"])
        #expect(link.arguments == ["q": "rust"])
    }

    // MARK: - What the question shows

    @Test func longFallbackTextNeverHidesTheArguments() throws {
        let text = String(repeating: "a", count: 1_000)
        let request = try Self.request(Self.base + "?fallbackText=\(text)&" + Self.arguments)
        let lines = request.message(from: .outside).components(separatedBy: "\n")
        #expect(lines.contains { $0.contains(#"{"q":"rust"}"#) })
        #expect(request.message(from: .outside).contains("720"))
        #expect(!request.message(from: .outside).contains(text))
        #expect(request.isAbridged)
        #expect(request.fullInput.contains(text))
        #expect(request.fullInput.contains(#"{"q":"rust"}"#))
    }

    @Test func aBuiltInLinkShowsBothItsArgumentsAndText() {
        let input = DeepLinkInput(
            fallbackText: String(repeating: "b", count: 1_000), arguments: .named(["branch": "main"]))
        let request = DeepLinkConsentRequest(
            name: "Deploy", parts: input.consentParts, key: "custom-command:x", asks: true)
        let lines = request.message(from: .outside).components(separatedBy: "\n")
        #expect(lines[1].contains(#"{"branch":"main"}"#))
        #expect(lines[2].contains("720"))
    }

    @Test func shortInputIsShownWholeWithNoWayToCopy() throws {
        let request = try Self.request(Self.base + "?fallbackText=hello")
        #expect(request.message(from: .outside).contains("hello"))
        #expect(!request.isAbridged)
    }

    @Test func aLineBreakInInputCannotFakeALineOfTheQuestion() throws {
        let request = try Self.request(Self.base + "?fallbackText=hi%0AAllow%20only%20links")
        let plain = try Self.request(Self.base + "?fallbackText=hi")
        #expect(
            request.message(from: .outside).components(separatedBy: "\n").count
                == plain.message(from: .outside).components(separatedBy: "\n").count)
        #expect(request.message(from: .outside).contains("hi⏎Allow"))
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

    private static func request(
        _ link: String, entryID: String? = nil, scheme: String = "tinycast-dev"
    ) throws -> DeepLinkConsentRequest {
        let url = try #require(URL(string: link))
        let parsed = try #require(ExtensionDeepLink.parse(url: url, scheme: scheme))
        return parsed.consentRequest(
            commandTitle: "Search Issues", extensionTitle: "GitHub", entryID: entryID ?? Self.entryID)
    }
}
