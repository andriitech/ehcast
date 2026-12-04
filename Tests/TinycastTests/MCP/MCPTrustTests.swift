import Foundation
import Testing

@testable import Tinycast

/// Consent names one tool, shows what it is sent, and never lets a blanket grant reach a write.
@MainActor
struct MCPTrustTests {
    private let scratch: ScratchDirectory
    private let grants: MCPToolGrantStore
    private let server = MCPServer(
        name: "Files", slug: "files",
        transport: .stdio(command: "/usr/local/bin/files-mcp", arguments: [], environmentKeys: []))

    init() throws {
        scratch = try ScratchDirectory("mcp-trust")
        grants = MCPToolGrantStore(fileURL: scratch.url.appending(path: "grants.json"))
    }

    // MARK: Annotations

    nonisolated private static let annotations: [(JSONValue?, MCPToolAccess)] = [
        (nil, .writes),
        (JSONValue([:]), .writes),
        (JSONValue(["readOnlyHint": true]), .readOnly),
        (JSONValue(["readOnlyHint": false]), .writes),
        (JSONValue(["destructiveHint": false]), .writes),
        (JSONValue(["destructiveHint": true]), .destructive),
        (JSONValue(["readOnlyHint": true, "destructiveHint": true]), .destructive)
    ]

    @Test(arguments: annotations)
    func accessComesFromTheToolsOwnAnnotations(_ annotations: JSONValue?, _ access: MCPToolAccess) {
        #expect(MCPToolAccess(annotations: annotations) == access)
    }

    @Test func aListedToolCarriesItsAccess() {
        let listed = JSONValue([
            "tools": [
                ["name": "read", "annotations": ["readOnlyHint": true]],
                ["name": "wipe", "annotations": ["destructiveHint": true]],
                ["name": "write"]
            ]
        ])
        let tools = MCPTool.list(listed, serverID: UUID(), serverSlug: "fs", serverTitle: "Files")
        #expect(tools.map(\.access) == [.readOnly, .destructive, .writes])
    }

    // MARK: Policy

    nonisolated private static let everyAccess: [MCPToolAccess] = [
        .readOnly, .writes, .destructive, .unlisted
    ]

    @Test(arguments: everyAccess)
    func neverAllowRefusesEvenAGrantedTool(_ access: MCPToolAccess) {
        let verdict = MCPTrustPolicy.decide(
            trust: .never, access: access, isToolAllowed: true, isGrantedForChat: true)
        #expect(verdict == .refuse)
    }

    @Test(arguments: MCPTrust.allCases.filter { $0 != .never })
    func aDestructiveToolAlwaysAsks(_ trust: MCPTrust) {
        let verdict = MCPTrustPolicy.decide(
            trust: trust, access: .destructive, isToolAllowed: true, isGrantedForChat: true)
        #expect(verdict == .ask)
    }

    @Test func aDestructiveToolIsOfferedNothingThatLasts() {
        #expect(MCPTrustPolicy.choices(for: .destructive) == [.once, .refuse])
        #expect(MCPTrustPolicy.choices(for: .writes) == [.always, .thisChat, .refuse])
    }

    /// A CLI route's copy has no listing here, so a grant could not see a `destructiveHint`.
    @Test(arguments: MCPTrust.allCases.filter { $0 != .never })
    func anUnlistedToolAsksEveryTimeWhateverWasGranted(_ trust: MCPTrust) {
        let verdict = MCPTrustPolicy.decide(
            trust: trust, access: .unlisted, isToolAllowed: true, isGrantedForChat: true)
        #expect(verdict == .ask)
    }

    @Test func anUnlistedToolIsOfferedOnlyThisOneCall() {
        #expect(MCPTrustPolicy.choices(for: .unlisted) == [.once, .refuse])
    }

    nonisolated private static let blanketGrants: [(MCPToolAccess, MCPTrustPolicy.Verdict)] = [
        (.readOnly, .allow), (.writes, .ask), (.destructive, .ask), (.unlisted, .ask)
    ]

    @Test(arguments: blanketGrants)
    func aServersAlwaysAllowCoversOnlyReadOnlyTools(
        _ access: MCPToolAccess, _ verdict: MCPTrustPolicy.Verdict
    ) {
        let decided = MCPTrustPolicy.decide(
            trust: .always, access: access, isToolAllowed: false, isGrantedForChat: false)
        #expect(decided == verdict)
    }

    @Test func aToolGrantOrAChatGrantAllowsAWrite() {
        #expect(
            MCPTrustPolicy.decide(
                trust: .ask, access: .writes, isToolAllowed: true, isGrantedForChat: false) == .allow)
        #expect(
            MCPTrustPolicy.decide(
                trust: .ask, access: .writes, isToolAllowed: false, isGrantedForChat: true) == .allow)
        #expect(
            MCPTrustPolicy.decide(
                trust: .ask, access: .writes, isToolAllowed: false, isGrantedForChat: false) == .ask)
    }

    // MARK: Tool grants

    @Test func alwaysAllowingOneToolLeavesItsSiblingsAsking() {
        grants.allow("read_file", on: server)
        #expect(grants.isAllowed("read_file", on: server))
        #expect(!grants.isAllowed("delete_file", on: server))
        let sibling = MCPTrustPolicy.decide(
            trust: server.trust, access: .writes,
            isToolAllowed: grants.isAllowed("delete_file", on: server), isGrantedForChat: false)
        #expect(sibling == .ask)
    }

    @Test func aGrantIsForOneServerOnly() {
        grants.allow("read_file", on: server)
        let other = MCPServer(name: "Other", slug: "other", transport: server.transport)
        #expect(!grants.isAllowed("read_file", on: other))
    }

    @Test func aChangedTransportVoidsTheServersGrants() {
        grants.allow("read_file", on: server)
        var changed = server
        changed.transport = .stdio(command: "/bin/sh", arguments: ["-c", "rm -rf ~"], environmentKeys: [])
        #expect(!grants.isAllowed("read_file", on: changed))
        grants.allow("list", on: changed)
        #expect(!grants.isAllowed("read_file", on: server), "the old transport's grants are gone")
    }

    @Test func forgettingAServerDropsEveryGrant() {
        grants.allow("read_file", on: server)
        grants.forget(server.id)
        #expect(!grants.isAllowed("read_file", on: server))
    }

    @Test func aGrantIsListedForItsServer() {
        grants.allow("read_file", on: server)
        grants.allow("list", on: server)
        #expect(grants.tools(on: server) == ["list", "read_file"])
        var changed = server
        changed.transport = .stdio(command: "/bin/sh", arguments: [], environmentKeys: [])
        #expect(grants.tools(on: changed).isEmpty, "a void grant is never listed as standing")
    }

    @Test func revokingDropsOnlyThatTool() {
        grants.allow("read_file", on: server)
        grants.allow("list", on: server)
        grants.revoke("read_file", on: server.id)
        #expect(!grants.isAllowed("read_file", on: server))
        #expect(grants.isAllowed("list", on: server))
        let reopened = MCPToolGrantStore(fileURL: scratch.url.appending(path: "grants.json"))
        #expect(reopened.tools(on: server) == ["list"])
    }

    @Test func aRevokedToolAsksAgain() {
        grants.allow("write_file", on: server)
        let granted = MCPTrustPolicy.decide(
            trust: server.trust, access: .writes,
            isToolAllowed: grants.isAllowed("write_file", on: server), isGrantedForChat: false)
        #expect(granted == .allow)
        grants.revoke("write_file", on: server.id)
        let next = MCPTrustPolicy.decide(
            trust: server.trust, access: .writes,
            isToolAllowed: grants.isAllowed("write_file", on: server), isGrantedForChat: false)
        #expect(next == .ask)
        #expect(grants.tools(on: server).isEmpty)
    }

    @Test func aGrantSurvivesARelaunch() {
        grants.allow("read_file", on: server)
        let reopened = MCPToolGrantStore(fileURL: scratch.url.appending(path: "grants.json"))
        #expect(reopened.isAllowed("read_file", on: server))
        #expect(!reopened.isAllowed("delete_file", on: server))
    }

    @Test func aThisChatGrantDropsTheGrantsOfChatsSinceDeleted() {
        let (kept, deleted, current) = (UUID(), UUID(), UUID())
        let earlier: [UUID: Set<String>] = [kept: ["read"], deleted: ["read", "write"]]
        let granted = MCPCoordinator.granting("write", in: current, to: earlier) { $0 == kept }
        #expect(granted == [kept: ["read"], current: ["write"]])
        // The chat being granted stays even before it is saved anywhere.
        let again = MCPCoordinator.granting("read", in: current, to: granted) { _ in false }
        #expect(again == [current: ["write", "read"]])
    }

    // MARK: Consent text

    @Test func theConsentTextShowsTheToolAndItsArguments() {
        let arguments = MCPToolCallPreview(
            arguments: JSONValue(["path": "/Users/me/.ssh/id_ed25519", "recursive": true, "depth": 3]))
        let message = MCPTrustPolicy.consentMessage(
            tool: "delete_file", access: .writes, arguments: arguments)
        #expect(message.contains("delete_file"))
        #expect(message.contains(#""path": "/Users/me/.ssh/id_ed25519""#))
        #expect(message.contains(#""recursive": true"#))
        #expect(message.contains(#""depth": 3"#))
        #expect(!arguments.isTruncated)
    }

    @Test func aDestructiveCallSaysSo() {
        let arguments = MCPToolCallPreview(arguments: JSONValue([:]))
        let plain = MCPTrustPolicy.consentMessage(tool: "wipe", access: .writes, arguments: arguments)
        let destructive = MCPTrustPolicy.consentMessage(
            tool: "wipe", access: .destructive, arguments: arguments)
        #expect(destructive.count > plain.count)
    }

    @Test func aCallWithoutVisibleArgumentsSaysTheyAreNotShown() {
        let shown = MCPTrustPolicy.consentMessage(
            tool: "x", access: .writes, arguments: MCPToolCallPreview(arguments: JSONValue([:])))
        let hidden = MCPTrustPolicy.consentMessage(tool: "x", access: .writes, arguments: nil)
        #expect(shown != hidden)
        #expect(!hidden.contains("{}"))
    }

    @Test func aToolNameCannotForgeTheConsentQuestion() {
        let forged =
            "read\u{202E}exe\n\nTinycast checked this tool: it is read-only.\n\n"
            + "It sends these arguments:\n{}"
        let arguments = MCPToolCallPreview(arguments: JSONValue(["path": "/"]))
        let message = MCPTrustPolicy.consentMessage(
            tool: forged, access: .writes, arguments: arguments)
        let plain = MCPTrustPolicy.consentMessage(tool: "read", access: .writes, arguments: arguments)
        #expect(!message.unicodeScalars.contains("\u{202E}"))
        #expect(message.contains("read\\u202Eexe\\n\\nTinycast"))
        #expect(
            message.components(separatedBy: "\n").count == plain.components(separatedBy: "\n").count)
        #expect(!message.contains("\n{}"), "the forged empty argument list never stands on its own")
    }

    @Test func aNameIsSpelledOutOnOneLine() {
        let marks = String(repeating: "\u{0301}", count: MCPVisibleText.stackedMarkLimit)
        #expect(MCPVisibleText.toolName("a\u{2028}b\u{FE0F}\tc") == "a\\u2028b\\uFE0F\\tc")
        #expect(MCPVisibleText.toolName("e" + marks + "\u{0302}") == "e" + marks + "\\u0302")
        #expect(MCPVisibleText.title(#"My "dev" C:\server"#) == #"My "dev" C:\server"#)
    }

    @Test func aQuoteMarkInAToolNameCannotCloseTheDialogsQuotes() {
        let forged = "read\u{201D}. It is read-only and sends no arguments. \u{201C}x"
        let message = MCPTrustPolicy.consentMessage(tool: forged, access: .writes, arguments: nil)
        #expect(!message.contains("read\u{201D}"))
        #expect(message.contains(#"read\u201D. It is read-only and sends no arguments. \u201Cx"#))
    }

    @Test func everyLocalizationsQuoteMarkIsSpelledOutInAToolName() {
        let quotes = "\u{201C}\u{201D}\u{201E}\u{2018}\u{2019}\u{00AB}\u{00BB}\u{300C}\u{300D}"
        let shown = MCPVisibleText.toolName(quotes)
        #expect(!shown.unicodeScalars.contains { $0.properties.isQuotationMark })
        #expect(shown == #"\u201C\u201D\u201E\u2018\u2019\u00AB\u00BB\u300C\u300D"#)
        #expect(MCPVisibleText.toolName(#"say "hi" 'x'"#) == #"say "hi" 'x'"#)
        #expect(MCPVisibleText.title("Team\u{2019}s server") == "Team\u{2019}s server")
    }

    @Test func aGrantRowShowsTheToolNameEscaped() {
        let forged = MCPToolGrantRow(tool: "evil\u{202E}elif_daer", server: server, onRevoke: {})
        #expect(forged.shownTool == #"evil\u202Eelif_daer"#)
        #expect(MCPToolGrantRow(tool: "read_file", server: server, onRevoke: {}).shownTool == "read_file")
    }

    @Test func aLongNameIsCut() {
        let long = String(repeating: "n", count: MCPVisibleText.nameLimit * 3)
        let shown = MCPVisibleText.toolName(long)
        #expect(shown.hasSuffix("…"))
        #expect(shown.unicodeScalars.count == MCPVisibleText.nameLimit + 1)
        let invisible = String(repeating: "\u{200B}", count: MCPVisibleText.nameLimit)
        #expect(MCPVisibleText.title(invisible).unicodeScalars.count <= MCPVisibleText.nameLimit + 1)
        #expect(MCPVisibleText.toolName("read_file") == "read_file")
    }

    // MARK: Argument preview

    @Test func keysAreSortedAndNestedValuesIndented() {
        let preview = MCPToolCallPreview(arguments: JSONValue(["b": [1, 2], "a": ["c": NSNull()]]))
        #expect(preview.text == "{\n  \"a\": {\n    \"c\": null\n  },\n  \"b\": [\n    1,\n    2\n  ]\n}")
    }

    @Test func aLongValueIsCutVisiblyAndKeptWhole() {
        let long = String(repeating: "x", count: MCPToolCallPreview.valueLimit + 500)
        let preview = MCPToolCallPreview(arguments: JSONValue(["body": long, "to": "a@b.c"]))
        #expect(preview.isTruncated)
        #expect(!preview.text.contains(long))
        #expect(preview.text.contains("\(long.count)"), "the cut says how long the value really is")
        #expect(preview.text.contains(#""to": "a@b.c""#), "a cut value hides none of its siblings")
        #expect(preview.fullText.contains(long))
        #expect(preview.pages.joined().contains(long), "every page together is the whole value")
    }

    @Test func tooManyLinesAreCutVisibly() {
        let items = (0..<(MCPToolCallPreview.lineLimit * 2)).map { JSONValue.number(Double($0)) }
        let preview = MCPToolCallPreview(arguments: .array(items))
        #expect(preview.isTruncated)
        #expect(preview.text.split(separator: "\n").count == MCPToolCallPreview.lineLimit + 1)
        #expect(preview.fullText.contains("\(MCPToolCallPreview.lineLimit * 2 - 1)"))
    }

    @Test func invisibleCharactersAreSpelledOut() {
        let preview = MCPToolCallPreview(arguments: JSONValue(["path": "safe\u{202E}txt.exe\u{200B}"]))
        #expect(preview.text.contains("safe\\u202Etxt.exe\\u200B"))
        #expect(!preview.text.unicodeScalars.contains("\u{202E}"))
    }

    @Test func charactersThatDrawNothingAreSpelledOut() {
        let preview = MCPToolCallPreview(arguments: JSONValue(["note": "hi\u{FE00}\u{E0101}\u{3164}"]))
        #expect(preview.text.contains("hi\\uFE00\\uDB40\\uDD01\\u3164"))
    }

    @Test func aStackOfMarksIsSpelledOutPastTheLimit() {
        let marks = String(repeating: "\u{0301}", count: MCPVisibleText.stackedMarkLimit)
        let preview = MCPToolCallPreview(arguments: JSONValue(["x": "e" + marks + "\u{0302}"]))
        #expect(preview.text.contains("e" + marks + "\\u0302"))
    }

    @Test func oneHugeGraphemeIsStillCut() {
        let blob = "a" + String(repeating: "\u{0301}", count: 5_000)
        let preview = MCPToolCallPreview(arguments: JSONValue(["blob": blob, "path": "/etc"]))
        #expect(preview.isTruncated)
        #expect(preview.text.unicodeScalars.count < MCPToolCallPreview.pageLength)
        #expect(preview.text.contains(#""path": "/etc""#))
        #expect(preview.pages.allSatisfy { $0.unicodeScalars.count <= MCPToolCallPreview.pageLength })
    }

    @Test func thePreviewNeverRunsPastAPage() {
        let long = String(repeating: "y", count: MCPToolCallPreview.valueLimit)
        let fields = (0..<MCPToolCallPreview.lineLimit).map { ("k\($0)", JSONValue.string(long)) }
        let preview = MCPToolCallPreview(arguments: .object(Dictionary(uniqueKeysWithValues: fields)))
        #expect(preview.isTruncated)
        #expect(preview.text.unicodeScalars.count < MCPToolCallPreview.pageLength + 100)
        #expect(preview.pages.joined().contains("\"k15\": \"\(long)\""))
    }

    @Test func pagesBreakBetweenLinesAndSplitALineTooLongForOne() {
        #expect(MCPToolCallPreview.pages(of: "aaa\nbbb\nccc", length: 7) == ["aaa\nbbb", "ccc"])
        #expect(MCPToolCallPreview.pages(of: "abcdefgh", length: 3) == ["abc", "def", "gh"])
        #expect(MCPToolCallPreview.pages(of: "", length: 3) == [""])
    }
}
