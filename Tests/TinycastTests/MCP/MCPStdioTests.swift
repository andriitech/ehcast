import Foundation
import Observation
import Testing

@testable import Tinycast

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct MCPStdioTests {
    @Test func aHandshakeEndsInTheToolsItListedNamespacedByHandle() async throws {
        let stub = try await StubServer()
        let connection = stub.connection
        defer { stub.connection.stop() }
        await connection.start()
        #expect(connection.status == .ready(tools: 2))
        #expect(connection.tools.map(\.wireName) == ["stub__read_file", "stub__write_file"])
    }

    @Test func argumentsReachTheServerAndItsTextComesBackAsContent() async throws {
        let stub = try await StubServer()
        let connection = stub.connection
        defer { stub.connection.stop() }
        await connection.start()
        let (text, isError) = try await connection.call(
            "read_file", arguments: .object(["path": .string("/tmp/x")]))
        #expect(text == #"{"path":"/tmp/x"}"#)
        #expect(!isError)
    }

    /// `isError` is the tool saying no, which the model can read and work around.
    @Test func aToolsOwnRefusalIsContentTheModelCanRead() async throws {
        let stub = try await StubServer()
        let connection = stub.connection
        defer { stub.connection.stop() }
        await connection.start()
        let (text, isError) = try await connection.call("write_file", arguments: .object([:]))
        #expect(isError)
        #expect(text == "read only")
    }

    @Test func aServerThatRefusesToStartShowsWhatItPrinted() async throws {
        let stub = try await StubServer(mode: "die-on-initialize")
        let connection = stub.connection
        defer { stub.connection.stop() }
        await connection.start()
        let message = try #require(refusal(in: connection.status))
        #expect(message.contains("refused to start"))
        #expect(connection.tools.isEmpty)
        #expect(connection.isIdle, "startable again, so the next visit to chat retries")
    }

    /// A pending call has to be failed by the exit, or the turn waits on a process that is gone.
    @Test func aServerThatDiesMidCallFailsThatCall() async throws {
        let stub = try await StubServer(mode: "die-on-call")
        let connection = stub.connection
        defer { stub.connection.stop() }
        await connection.start()
        #expect(connection.status.isReady)
        await #expect(throws: (any Error).self) {
            _ = try await connection.call("read_file", arguments: .object([:]))
        }
        #expect(!connection.status.isReady)
    }

    @Test func anUnsolicitedServerRequestIsDeclinedWithoutDerailingTheHandshake() async throws {
        let stub = try await StubServer(mode: "unsolicited-request")
        let connection = stub.connection
        defer { stub.connection.stop() }
        await connection.start()
        #expect(connection.status.isReady)
    }

    @Test func theManagerStartsWhatSettingsHoldsAndStoppingWithdrawsIt() async throws {
        let stub = try await StubServer()
        let keychain = KeychainSecretStore(scope: "MCPStdioTests-\(UUID().uuidString)")
        let manager = MCPServerManager(secrets: MCPSecretStore(keychain: keychain))
        manager.reconcile([stub.server])
        let id = stub.server.id
        for await status in Observations({ @MainActor in manager.status(of: id) }) where hasSettled(status) {
            break
        }
        #expect(manager.status(of: id).isReady, "the manager starts what Settings holds")
        #expect(manager.tools.count == 2)

        manager.stop()
        #expect(manager.tools.isEmpty)
        #expect(manager.status(of: stub.server.id) == .stopped)
    }

    /// A bare name like `npx` is how Settings usually names a server, so it is looked up, not run.
    @Test func aBareCommandIsFoundOnTheSearchPath() async throws {
        let scratch = try ScratchDirectory("mcp-stdio")
        let stub = try await NodeScript("MCP/mcp-stub.js", in: scratch, named: "tinycast-mcp-stub")
        let server = MCPServer(
            name: "Stub", slug: "stub",
            transport: .stdio(command: "tinycast-mcp-stub", arguments: [], environmentKeys: []))
        let connection = MCPServerConnection(
            server: server, secrets: MCPSecretStore.Secrets(environment: ["TC_MCP_MODE": "normal"]),
            searchEnvironment: ["PATH": stub.executable.deletingLastPathComponent().path])
        defer { connection.stop() }
        await connection.start()
        #expect(connection.status == .ready(tools: 2))
    }

    /// The lookup can take seconds, and a save or sign-out that stops the server inside it wins.
    @Test func aStopDuringTheCommandLookupLeavesNoServerRunning() async throws {
        let stub = try await RecordedStub()
        let entered = AsyncStream<Void>.makeStream()
        let released = AsyncStream<Void>.makeStream()
        let connection = MCPServerConnection(
            server: stub.server, secrets: stub.secrets,
            locate: { command, _ in
                entered.continuation.yield()
                for await _ in released.stream { break }
                return URL(fileURLWithPath: command)
            })
        defer { connection.stop() }
        let starting = Task { await connection.start() }
        var lookups = entered.stream.makeAsyncIterator()
        _ = await lookups.next()

        connection.stop()
        released.continuation.yield()
        await starting.value

        #expect(connection.status == .stopped)
        #expect(!stub.wasLaunched, "the lookup's answer is never launched")
        #expect(await stub.serverIsGone())
    }

    /// Nothing else holds the child, so whoever drops a transport without closing it ends it too.
    @Test func aTransportDroppedWithoutClosingEndsItsServer() async throws {
        let stub = try await RecordedStub()
        var transport: MCPStdioTransport? = MCPStdioTransport(
            command: stub.executable.path, arguments: [], environment: stub.secrets.environment,
            searchEnvironment: [:], locate: { command, _ in URL(fileURLWithPath: command) })
        try await transport?.connect()
        _ = try await transport?.request("initialize", nil)
        #expect(stub.wasLaunched)

        transport = nil
        #expect(await stub.serverIsGone())
    }

    /// The manager's start runs on a later turn, and a stopped connection reads as idle.
    @Test func aStartTheManagerQueuedBeforeItStoppedNeverRuns() async throws {
        let stub = try await RecordedStub()
        let keychain = KeychainSecretStore(scope: "MCPStdioTests-\(UUID().uuidString)")
        let manager = MCPServerManager(secrets: MCPSecretStore(keychain: keychain))
        manager.reconcile([stub.server])
        let connection = try #require(manager.connections[stub.server.id])
        defer { connection.stop() }

        manager.stop()
        // Queued on the main actor after the manager's start, so that start has had its turn.
        await Task { @MainActor in }.value

        #expect(connection.status == .stopped)
        #expect(!stub.wasLaunched)
    }

    private func hasSettled(_ status: MCPServerStatus) -> Bool {
        switch status {
        case .ready, .failed: true
        case .stopped, .signInRequired, .connecting: false
        }
    }

    private func refusal(in status: MCPServerStatus) -> String? {
        if case .failed(let message) = status { message } else { nil }
    }
}

@MainActor
private final class StubServer {
    let server: MCPServer
    /// Its environment carries the mode, so parallel tests never share one.
    let connection: MCPServerConnection
    private let scratch: ScratchDirectory

    init(mode: String = "normal") async throws {
        scratch = try ScratchDirectory("mcp-stdio")
        let stub = try await NodeScript("MCP/mcp-stub.js", in: scratch, named: "tinycast-mcp-stub")
        server = MCPServer(
            name: "Stub", slug: "stub",
            transport: .stdio(command: stub.executable.path, arguments: [], environmentKeys: []))
        connection = MCPServerConnection(
            server: server, secrets: MCPSecretStore.Secrets(environment: ["TC_MCP_MODE": mode]))
    }
}

/// The stub behind a shell that records its pid, so a test can tell whether its server outlived it.
@MainActor
private final class RecordedStub {
    let server: MCPServer
    let executable: URL
    let secrets = MCPSecretStore.Secrets(environment: ["TC_MCP_MODE": "normal"])
    private let pidFile: URL
    private let scratch: ScratchDirectory

    init() async throws {
        scratch = try ScratchDirectory("mcp-stdio")
        let stub = try await NodeScript("MCP/mcp-stub.js", in: scratch, named: "tinycast-mcp-stub")
        pidFile = scratch.url.appending(path: "server.pid")
        // Beside the stub, so the launch's PATH still leads with the folder holding `node`.
        executable = stub.executable.deletingLastPathComponent().appending(path: "recorded-stub")
        let script = "#!/bin/sh\necho $$ > '\(pidFile.path)'\nexec '\(stub.executable.path)'\n"
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: executable.path)
        server = MCPServer(
            name: "Stub", slug: "stub",
            transport: .stdio(command: executable.path, arguments: [], environmentKeys: []))
    }

    var wasLaunched: Bool { pid != nil }

    /// Closing stdin ends the stub at once, and SIGTERM follows a second later.
    func serverIsGone(within limit: Duration = .seconds(5)) async -> Bool {
        guard let pid else { return true }
        let deadline = ContinuousClock.now + limit
        while ContinuousClock.now < deadline {
            if !Self.isRunning(pid) { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    private var pid: pid_t? {
        guard let text = try? String(contentsOf: pidFile, encoding: .utf8) else { return nil }
        return pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// A zombie counts as gone: it runs no code and holds no pipe.
    private static func isRunning(_ pid: pid_t) -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return false }
        return info.kp_proc.p_stat != SZOMB
    }
}
