import Foundation
import Testing

@testable import Tinycast

struct FinderInfoScriptTests {
    static let hostilePaths = [
        "/Applications/Plain.app",
        "/Applications/With Spaces & 'Quotes'.app",
        "/Applications/Evil\" as alias)\ndo shell script \"touch /tmp/pwned\"\n--.app",
        "/tmp/back\\slash\\\"quote\r\ttab.app",
    ]

    @Test(arguments: hostilePaths)
    func thePathIsTheHandlersOnlyArgument(_ path: String) throws {
        let event = FinderInfoScript.invocation(with: path)
        let arguments = try #require(event.paramDescriptor(forKeyword: keyDirectObject))
        #expect(arguments.numberOfItems == 1)
        #expect(arguments.atIndex(1)?.stringValue == path)
    }

    @Test(arguments: hostilePaths)
    func theHandlerReceivesThePathVerbatim(_ path: String) throws {
        let echo = """
            on showInfo(posixPath)
                return posixPath
            end showInfo
            """
        let result = try #require(FinderInfoScript.call(echo, with: path))
        #expect(result.stringValue == path)
    }

    @Test func theScriptSourceNeverCarriesAPath() {
        #expect(!FinderInfoScript.source.contains("/"))
        #expect(!FinderInfoScript.source.contains("do shell script"))
        #expect(FinderInfoScript.source.lowercased().contains("on \(FinderInfoScript.handlerName)("))
    }

    @Test func theFinderScriptCompiles() throws {
        let script = try #require(NSAppleScript(source: FinderInfoScript.source))
        var errorInfo: NSDictionary?
        #expect(script.compileAndReturnError(&errorInfo))
        #expect(errorInfo == nil)
    }

    @Test func aScriptThatFailsToRunReportsFailure() {
        #expect(FinderInfoScript.call("on showInfo(posixPath)\nerror \"no\"\nend showInfo", with: "/") == nil)
    }
}
