import Foundation
import Synchronization

/// One `URLSessionWebSocketTask` per socket, read by the single `receive` JS keeps in flight.
final class ExtensionWebSocketBridge: NSObject, Sendable, URLSessionWebSocketDelegate {
    private struct Connection {
        let task: URLSessionWebSocketTask
        var opening: CheckedContinuation<String, Error>?
    }

    private let connections = Mutex<[Int: Connection]>([:])
    private let sessionBox = Mutex<URLSession?>(nil)

    enum SocketError: LocalizedError {
        case badURL(String)
        case closed
        case unknown(String)

        var errorDescription: String? {
            switch self {
            case .badURL(let url): return "Invalid WebSocket URL: \(url)"
            case .closed: return "The WebSocket is closed."
            case .unknown(let method): return "Unknown host call 'websocket.\(method)'."
            }
        }
    }

    func perform(method: String, arguments: [RenderValue]) async throws -> Any? {
        let fields = arguments.first?.objectValue ?? [:]
        switch method {
        case "open": return try await open(fields)
        case "receive": return try await receive(id: whole(arguments.first))
        case "send": return try await send(fields)
        case "ping": return try await ping(whole(fields["id"]))
        case "close":
            close(
                id: whole(fields["id"]), code: whole(fields["code"], or: 1000),
                reason: fields["reason"]?.stringValue ?? "")
            return nil
        default: throw SocketError.unknown(method)
        }
    }

    private func whole(_ value: RenderValue?, or fallback: Int = 0) -> Int {
        value?.doubleValue.flatMap(Int.init(exactly:)) ?? fallback
    }

    /// The context is thrown away between commands, so nothing would read these again.
    func closeAll() {
        let (session, open) = sessionBox.withLock { box -> (URLSession?, [Connection]) in
            let open = connections.withLock { state -> [Connection] in
                let all = Array(state.values)
                state.removeAll()
                return all
            }
            let session = box
            box = nil
            return (session, open)
        }
        for connection in open {
            connection.opening?.resume(throwing: SocketError.closed)
            connection.task.cancel(with: .goingAway, reason: nil)
        }
        // A session holds its delegate strongly until it is invalidated.
        session?.invalidateAndCancel()
    }

    // MARK: - Calls

    private func open(_ fields: [String: RenderValue]) async throws -> [String: Any] {
        let text = fields["url"]?.stringValue ?? ""
        guard let url = URL(string: text), url.scheme == "ws" || url.scheme == "wss" else {
            throw SocketError.badURL(text)
        }
        var request = URLRequest(url: url)
        for (name, value) in fields["headers"]?.objectValue ?? [:] {
            guard let header = value.stringValue else { continue }
            request.setValue(header, forHTTPHeaderField: name)
        }
        let protocols = (fields["protocols"]?.arrayValue ?? []).compactMap(\.stringValue)
        if !protocols.isEmpty {
            request.setValue(protocols.joined(separator: ", "), forHTTPHeaderField: "Sec-WebSocket-Protocol")
        }
        var id = 0
        let negotiated = try await withCheckedThrowingContinuation { continuation in
            let task = makeTask(request, opening: continuation)
            id = task.taskIdentifier
            task.resume()
        }
        return ["id": id, "protocol": negotiated]
    }

    private func receive(id: Int) async throws -> [String: Any] {
        guard let task = connections.withLock({ $0[id]?.task }) else { throw SocketError.closed }
        do {
            switch try await task.receive() {
            case .string(let text): return ["type": "text", "text": text]
            case .data(let data): return ["type": "binary", "base64": data.base64EncodedString()]
            @unknown default: return ["type": "text", "text": ""]
            }
        } catch {
            connections.withLock { if $0[id]?.task === task { $0[id] = nil } }
            let code = task.closeCode
            let clean = code != .invalid
            return [
                "type": "close",
                "code": clean ? code.rawValue : 1006,
                "reason": String(data: task.closeReason ?? Data(), encoding: .utf8) ?? "",
                "abnormal": !clean
            ]
        }
    }

    private func send(_ fields: [String: RenderValue]) async throws -> Any? {
        let id = whole(fields["id"])
        guard let task = connections.withLock({ $0[id]?.task }) else { throw SocketError.closed }
        if let base64 = fields["base64"]?.stringValue, let data = Data(base64Encoded: base64) {
            try await task.send(.data(data))
        } else {
            try await task.send(.string(fields["text"]?.stringValue ?? ""))
        }
        return nil
    }

    private func ping(_ id: Int) async throws -> Any? {
        guard let task = connections.withLock({ $0[id]?.task }) else { throw SocketError.closed }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            task.sendPing { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
        return nil
    }

    private func close(id: Int, code: Int, reason: String) {
        guard let connection = connections.withLock({ $0.removeValue(forKey: id) }) else { return }
        let closeCode = URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .normalClosure
        connection.task.cancel(with: closeCode, reason: reason.data(using: .utf8))
    }

    // MARK: - Session

    /// Registered under the session lock, so `closeAll` never misses it or invalidates under it.
    private func makeTask(
        _ request: URLRequest, opening: CheckedContinuation<String, Error>
    ) -> URLSessionWebSocketTask {
        sessionBox.withLock { box in
            let session = box ?? makeSession()
            box = session
            let task = session.webSocketTask(with: request)
            connections.withLock { $0[task.taskIdentifier] = Connection(task: task, opening: opening) }
            return task
        }
    }

    /// Private and ephemeral, like every other networked surface: no cookie jar, no shared cache.
    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    // MARK: - URLSessionWebSocketDelegate

    func urlSession(
        _ session: URLSession, webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocolName: String?
    ) {
        finishOpening(webSocketTask, result: .success(protocolName ?? ""))
    }

    /// The only place a failed handshake surfaces: `receive` is never reached when one fails.
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finishOpening(task, result: .failure(error ?? SocketError.closed))
    }

    /// Matched by task, not id: a new session numbers its tasks from the start again.
    private func finishOpening(_ task: URLSessionTask, result: Result<String, Error>) {
        let id = task.taskIdentifier
        let continuation = connections.withLock { state -> CheckedContinuation<String, Error>? in
            guard state[id]?.task === task, let opening = state[id]?.opening else { return nil }
            state[id]?.opening = nil
            if case .failure = result { state[id] = nil }
            return opening
        }
        continuation?.resume(with: result)
    }
}
