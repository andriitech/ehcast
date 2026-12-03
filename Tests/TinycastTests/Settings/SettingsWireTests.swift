import Foundation
import Testing

@testable import Tinycast

/// Settings is its own process, so what it lists and revokes is only what survives the pipe.
struct SettingsWireTests {
    private static let maximum = 1 << 20

    private func roundTrip<Value: Codable>(_ value: Value) throws -> Value? {
        let pipe = Pipe()
        try PipeFraming.write(value, to: pipe.fileHandleForWriting, maximum: Self.maximum)
        try pipe.fileHandleForWriting.close()
        return try PipeFraming.read(Value.self, from: pipe.fileHandleForReading, maximum: Self.maximum)
    }

    @Test func aRevokeCallNamesTheServerAndTheTool() throws {
        let callID = UUID()
        let serverID = UUID()
        let sent = SettingsWire.ToMainApp.call(callID, .mcp(.revokeToolGrant(serverID, tool: "read_file")))
        guard case .call(let id, .mcp(.revokeToolGrant(let server, let tool))) = try roundTrip(sent)
        else {
            Issue.record("the revoke call did not survive the wire")
            return
        }
        #expect(id == callID)
        #expect(server == serverID)
        #expect(tool == "read_file")
    }

    @Test func theStatusCarriesEachServersToolGrants() throws {
        var status = MainAppStatus()
        status.mcpToolGrants = [UUID(): ["list_files", "read_file"], UUID(): ["search"]]
        guard case .status(let received) = try roundTrip(SettingsWire.ToSettings.status(status)) else {
            Issue.record("the status did not survive the wire")
            return
        }
        #expect(received.mcpToolGrants == status.mcpToolGrants)
        #expect(received == status)
    }
}
