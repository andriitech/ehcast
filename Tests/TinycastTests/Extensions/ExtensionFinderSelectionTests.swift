import Foundation
import Testing

@testable import Tinycast

@MainActor
struct ExtensionFinderSelectionTests {
    private static func list(_ items: [NSAppleEventDescriptor]) -> NSAppleEventDescriptor {
        let list = NSAppleEventDescriptor.list()
        for item in items {
            list.insert(item, at: 0)
        }
        return list
    }

    private static func list(_ paths: [String]) -> NSAppleEventDescriptor {
        list(paths.map { NSAppleEventDescriptor(string: $0) })
    }

    @Test func aPathWithALinefeedStaysOnePath() {
        let crafted = "/Users/me/Downloads/a\n/Users/me/Documents"
        let paths = ExtensionHostBridge.finderSelectionPaths(
            from: Self.list([crafted, "/Users/me/Desktop/plain.txt"]))
        #expect(paths == [crafted, "/Users/me/Desktop/plain.txt"])
    }

    @Test(arguments: ["/a\r/b", "/a\u{2028}/b", "/a\u{2029}/b", "/Volumes/Share/", "/"])
    func anOddPathStaysOnePath(path: String) {
        let paths = ExtensionHostBridge.finderSelectionPaths(from: Self.list([path, "/c"]))
        #expect(paths == [path, "/c"])
    }

    @Test func listOrderIsKept() {
        let selected = ["/b", "/a", "/c"]
        #expect(ExtensionHostBridge.finderSelectionPaths(from: Self.list(selected)) == selected)
    }

    @Test func anEmptySelectionHasNoPaths() {
        #expect(ExtensionHostBridge.finderSelectionPaths(from: Self.list([String]())).isEmpty)
    }

    @Test func joinedTextIsNotSplitIntoPaths() {
        let text = NSAppleEventDescriptor(string: "/a\n/b")
        #expect(ExtensionHostBridge.finderSelectionPaths(from: text).isEmpty)
    }

    @Test(arguments: ["", "relative/path", "/a\0/etc/passwd"])
    func oneBadPathVoidsTheSelection(bad: String) {
        #expect(ExtensionHostBridge.finderSelectionPaths(from: Self.list(["/a", bad])).isEmpty)
    }

    @Test func aNonTextItemVoidsTheSelection() {
        let url = NSAppleEventDescriptor(fileURL: URL(fileURLWithPath: "/private/tmp"))
        let selection = Self.list([NSAppleEventDescriptor(string: "/a"), url])
        #expect(ExtensionHostBridge.finderSelectionPaths(from: selection).isEmpty)
    }

    @Test func theScriptShapeReadsAsWholePaths() throws {
        let script = """
            set paths to {}
            repeat with one in {("/tmp/a" & linefeed & "b") as POSIX file, "/private/" as POSIX file}
                set end of paths to POSIX path of one
            end repeat
            return paths
            """
        var error: NSDictionary?
        let result = try #require(NSAppleScript(source: script)).executeAndReturnError(&error)
        #expect(error == nil)
        #expect(ExtensionHostBridge.finderSelectionPaths(from: result) == ["/tmp/a\nb", "/private/"])
    }
}
