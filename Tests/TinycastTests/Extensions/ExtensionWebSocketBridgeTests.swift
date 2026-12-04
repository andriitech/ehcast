import Foundation
import Network
import Testing

@testable import Tinycast

@MainActor
struct ExtensionWebSocketBridgeTests {
    /// A loopback WebSocket server that sends every text message straight back.
    private struct EchoServer {
        let url: String
        let task: Task<Void, Error>

        static func start() async throws -> EchoServer {
            let listener = try NetworkListener(
                using: .parameters { WebSocket { TCP() } }
                    .localEndpoint(.hostPort(host: .ipv4(.loopback), port: .any)))
            let ready = AsyncStream<NWEndpoint.Port>.makeStream()
            listener.onStateUpdate { listener, state in
                switch state {
                case .ready:
                    if let port = listener.port { ready.continuation.yield(port) }
                    ready.continuation.finish()
                case .failed, .cancelled: ready.continuation.finish()
                default: break
                }
            }
            let task = Task {
                try await listener.run { connection in
                    while true {
                        let message = try await connection.receive()
                        try await connection.send(String(decoding: message.content, as: UTF8.self))
                    }
                }
            }
            var states = ready.stream.makeAsyncIterator()
            guard let port = await states.next() else {
                task.cancel()
                throw CancellationError()
            }
            return EchoServer(url: "ws://127.0.0.1:\(port.rawValue)", task: task)
        }
    }

    private static func open(_ bridge: ExtensionWebSocketBridge, _ url: String) async throws -> Double {
        let opened = try #require(
            try await bridge.perform(method: "open", arguments: [.object(["url": .string(url)])])
                as? [String: Any])
        return Double(try #require(opened["id"] as? Int))
    }

    private static func echo(_ bridge: ExtensionWebSocketBridge, id: Double, _ text: String) async throws
        -> String?
    {
        _ = try await bridge.perform(
            method: "send", arguments: [.object(["id": .number(id), "text": .string(text)])])
        let reply = try await bridge.perform(method: "receive", arguments: [.number(id)]) as? [String: Any]
        return reply?["text"] as? String
    }

    /// The session holds its delegate until invalidation finishes, which lands on its own queue.
    private static func released(_ bridge: () -> ExtensionWebSocketBridge?) async throws -> Bool {
        for _ in 0..<500 where bridge() != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        return bridge() == nil
    }

    @Test func closeAllReleasesABridgeWithAnOpenSocket() async throws {
        let server = try await EchoServer.start()
        defer { server.task.cancel() }
        weak var weakBridge: ExtensionWebSocketBridge?
        do {
            let bridge = ExtensionWebSocketBridge()
            weakBridge = bridge
            let id = try await Self.open(bridge, server.url)
            #expect(try await Self.echo(bridge, id: id, "hello") == "hello")
            bridge.closeAll()
        }
        #expect(try await Self.released { weakBridge })
    }

    @Test func closeAllReleasesABridgeWhoseHandshakeFailed() async throws {
        weak var weakBridge: ExtensionWebSocketBridge?
        do {
            let bridge = ExtensionWebSocketBridge()
            weakBridge = bridge
            await #expect(throws: (any Error).self) {
                try await Self.open(bridge, "ws://127.0.0.1:1")
            }
            bridge.closeAll()
        }
        #expect(try await Self.released { weakBridge })
    }

    @Test func aBridgeOpensAgainAfterCloseAll() async throws {
        let server = try await EchoServer.start()
        defer { server.task.cancel() }
        let bridge = ExtensionWebSocketBridge()
        let first = try await Self.open(bridge, server.url)
        bridge.closeAll()
        await #expect(throws: ExtensionWebSocketBridge.SocketError.self) {
            try await bridge.perform(method: "receive", arguments: [.number(first)])
        }
        let second = try await Self.open(bridge, server.url)
        #expect(try await Self.echo(bridge, id: second, "again") == "again")
        bridge.closeAll()
    }
}
