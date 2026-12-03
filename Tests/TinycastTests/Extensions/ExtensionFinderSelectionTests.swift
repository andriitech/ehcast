import Foundation
import Testing

@testable import Tinycast

@MainActor
struct ExtensionFinderSelectionTests {
    private static func list(_ paths: [String]) -> NSAppleEventDescriptor {
        let list = NSAppleEventDescriptor.list()
        for path in paths {
            list.insert(NSAppleEventDescriptor(string: path), at: 0)
        }
        return list
    }

    @Test func aPathWithALinefeedStaysOnePath() {
        let crafted = "/Users/me/Downloads/a\n/Users/me/Documents"
        let paths = ExtensionHostBridge.finderSelectionPaths(
            from: Self.list([crafted, "/Users/me/Desktop/plain.txt"]))
        #expect(paths == [crafted, "/Users/me/Desktop/plain.txt"])
    }

    @Test func listOrderIsKept() {
        let selected = ["/b", "/a", "/c"]
        #expect(ExtensionHostBridge.finderSelectionPaths(from: Self.list(selected)) == selected)
    }

    @Test func anEmptySelectionHasNoPaths() {
        #expect(ExtensionHostBridge.finderSelectionPaths(from: Self.list([])).isEmpty)
    }

    @Test func joinedTextIsNotSplitIntoPaths() {
        let text = NSAppleEventDescriptor(string: "/a\n/b")
        #expect(ExtensionHostBridge.finderSelectionPaths(from: text).isEmpty)
    }

    @Test func emptyItemsAreDropped() {
        #expect(ExtensionHostBridge.finderSelectionPaths(from: Self.list(["", "/a"])) == ["/a"])
    }
}
