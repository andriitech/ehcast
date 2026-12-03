import Foundation
import Testing

@testable import Tinycast

@Suite(.timeLimit(.minutes(1)))
struct ExtensionChildProcessTests {
    private let shims = ExtensionNodeShims()

    @Test func aSessionEndEndsAChildNobodyWaitedFor() async throws {
        let pid = try Self.start(["command": "/bin/sleep", "args": ["60"]], on: shims)
        let child = try #require(ExtensionAsyncProcess.uncollectedChild(pid))
        let stdout = try #require(child.task.standardOutput as? Pipe)

        shims.endChildren()

        #expect(ExtensionAsyncProcess.uncollectedChild(pid) == nil)
        await Task.detached { child.exit.wait() }.value
        #expect(child.task.terminationReason == .uncaughtSignal)
        #expect(throws: (any Error).self) { try stdout.fileHandleForReading.read(upToCount: 1) }
    }

    @Test func aSessionEndReachesAShellsOwnChildren() async throws {
        let pid = try Self.start(
            ["command": "sleep 60 & echo $!; wait", "shell": true], on: shims)
        let firstLine = try #require(
            try await ExtensionAsyncProcess.read([.number(Double(pid)), .number(1)]))
        let decoded = String(decoding: try #require(Data(base64Encoded: firstLine)), as: UTF8.self)
        let grandchild = try #require(pid_t(decoded.trimmingCharacters(in: .whitespacesAndNewlines)))
        let watch = ExitWatch(pid: grandchild)

        shims.endChildren()

        await watch.exited()
    }

    @Test func aReadInFlightReturnsAtSessionEnd() async throws {
        let pid = try Self.start(["command": "/bin/sleep", "args": ["60"]], on: shims)
        let child = try #require(ExtensionAsyncProcess.uncollectedChild(pid))
        let reading = Task.detached { child.output.read(1) }

        shims.endChildren()

        #expect(await reading.value == nil)
    }

    @Test func aSessionEndLeavesAnotherSessionsChildren() throws {
        let other = ExtensionNodeShims()
        let pid = try Self.start(["command": "/bin/sleep", "args": ["60"]], on: other)

        shims.endChildren()

        #expect(ExtensionAsyncProcess.uncollectedChild(pid) != nil)
        other.endChildren()
    }

    @Test func waitCollectsTheOutputAndForgetsTheChild() async throws {
        let pid = try Self.start(["command": "/bin/echo", "args": ["hi"]], on: shims)

        let result = try await ExtensionAsyncProcess.wait(.number(Double(pid)))

        let stdout = try #require(result["stdout"] as? String)
        #expect(Data(base64Encoded: stdout) == Data("hi\n".utf8))
        #expect(result["status"] as? Int == 0)
        #expect(ExtensionAsyncProcess.uncollectedChild(pid) == nil)
    }

    private static func start(_ spec: [String: Any], on shims: ExtensionNodeShims) throws -> Int32 {
        let arguments = String(decoding: try JSONSerialization.data(withJSONObject: [spec]), as: UTF8.self)
        let reply = shims.perform(api: "proc", method: "start", argsJSON: arguments)
        let envelope = try #require(
            try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
        return try #require((envelope["value"] as? NSNumber)?.int32Value)
    }
}

/// Registered while the process still runs, so its exit cannot slip past unseen.
private final class ExitWatch {
    private let source: DispatchSourceProcess
    private let stream: AsyncStream<Void>

    init(pid: pid_t) {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global())
        source.setEventHandler { continuation.finish() }
        source.resume()
        self.stream = stream
    }

    deinit { source.cancel() }

    func exited() async {
        for await _ in stream {}
    }
}
