import Foundation
import Testing

@testable import Tinycast

@Suite(.timeLimit(.minutes(1)))
struct PipeDrainTests {
    private static let shell = URL(fileURLWithPath: "/bin/sh")
    /// Exits at once but leaves a sleeper holding its stdout, as a daemonising build tool does.
    private static let orphaningScript = "echo built; sleep 30 &"
    /// Well past `PipeDrain.endGrace`, well short of the sleeper's 30 s.
    private static let bound: Duration = .seconds(10)

    @Test func returnsEverythingWrittenBeforeEndOfFile() async throws {
        let pipe = Pipe()
        let drain = PipeDrain(pipe)
        try pipe.fileHandleForWriting.write(contentsOf: Data("hello\nworld\n".utf8))
        try pipe.fileHandleForWriting.close()
        #expect(await Self.finish(drain) == Data("hello\nworld\n".utf8))
    }

    @Test func keepsOnlyTheTail() async throws {
        let pipe = Pipe()
        let drain = PipeDrain(pipe, keepingLast: 4)
        try pipe.fileHandleForWriting.write(contentsOf: Data("abcdefgh".utf8))
        try pipe.fileHandleForWriting.close()
        #expect(await Self.finish(drain) == Data("efgh".utf8))
    }

    @Test func givesUpOnAWriterThatNeverClosesAndClosesTheReadEnd() async throws {
        let pipe = Pipe()
        // The late write below must fail, not SIGPIPE the test host.
        #expect(fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0)
        let drain = PipeDrain(pipe)
        try pipe.fileHandleForWriting.write(contentsOf: Data("partial".utf8))
        let clock = ContinuousClock()
        let start = clock.now
        let data = await Self.finish(drain)
        #expect(clock.now - start < Self.bound)
        #expect(data == Data("partial".utf8))
        #expect(await Self.writeFails(to: pipe.fileHandleForWriting))
    }

    @Test func toolRunnerReturnsWhenADescendantHoldsTheOutput() async throws {
        let clock = ContinuousClock()
        let start = clock.now
        let result = try await ToolRunner.run(
            Self.shell, ["-c", Self.orphaningScript], timeout: 120)
        #expect(clock.now - start < Self.bound)
        #expect(result.status == 0)
        #expect(result.output == "built\n")
    }

    @Test func toolRunnerKeepsTheStatusAndMergedOutput() async throws {
        let result = try await ToolRunner.run(
            Self.shell, ["-c", "echo out; echo err >&2; exit 3"], timeout: nil)
        #expect(result.status == 3)
        #expect(result.output == "out\nerr\n")
    }

    @Test func installerReturnsWhenADescendantHoldsTheOutput() async throws {
        let scratch = try ScratchDirectory("pipe-drain")
        let clock = ContinuousClock()
        let start = clock.now
        let result = try await ExtensionInstaller().run(
            Self.shell, arguments: ["-c", Self.orphaningScript], in: scratch.url)
        #expect(clock.now - start < Self.bound)
        #expect(result.status == 0)
        #expect(result.output == "built\n")
    }

    /// FileHandle closes the descriptor a moment later, once its readability source cancels.
    private static func writeFails(to handle: FileHandle) async -> Bool {
        for _ in 0..<100 {
            do {
                try handle.write(contentsOf: Data("late".utf8))
            } catch {
                return true
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    private static func finish(_ drain: PipeDrain) async -> Data {
        await withCheckedContinuation { continuation in
            drain.finish { continuation.resume(returning: $0) }
        }
    }
}
