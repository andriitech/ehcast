import Foundation
import Synchronization

/// Bodies cross the bridge base64-encoded, so binary responses survive.
final class ExtensionFetcher: Sendable {
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        if configuration.responds(to: NSSelectorFromString("set_preventsAppSSO:")) {
            configuration.setValue(true, forKey: "_preventsAppSSO")
        }
        configuration.timeoutIntervalForRequest = 60
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration)
    }

    deinit { session.invalidateAndCancel() }

    enum FetchError: LocalizedError {
        case badURL(String)
        case socketUnavailable(String)

        var errorDescription: String? {
            switch self {
            case .badURL(let url): return "Invalid URL: \(url)"
            case .socketUnavailable(let path):
                return
                    "Could not connect to the local service. Start its app or check the socket path: \(path)"
            }
        }
    }

    func request(_ spec: RenderValue?) async throws -> [String: Any] {
        let fields = spec?.objectValue ?? [:]
        let urlString = fields["url"]?.stringValue ?? ""
        guard let url = URL(string: urlString), url.scheme != nil else {
            throw FetchError.badURL(urlString)
        }

        var request = URLRequest(url: url)
        request.httpMethod = fields["method"]?.stringValue ?? "GET"
        for (name, value) in fields["headers"]?.objectValue ?? [:] {
            guard let text = value.stringValue else { continue }
            request.setValue(text, forHTTPHeaderField: name)
        }
        if let base64 = fields["bodyBase64"]?.stringValue, let body = Data(base64Encoded: base64) {
            request.httpBody = body
        }

        let data: Data
        let response: URLResponse
        if let socketPath = fields["socketPath"]?.stringValue, !socketPath.isEmpty {
            (data, response) = try await Self.socketResponse(for: request, socketPath: socketPath)
        } else {
            (data, response) = try await session.data(for: request)
        }
        let http = response as? HTTPURLResponse
        var headers: [String: String] = [:]
        for (key, value) in http?.allHeaderFields ?? [:] {
            guard let name = key as? String, let text = value as? String else { continue }
            headers[name.lowercased()] = text
        }
        let status = http?.statusCode ?? 200
        return [
            "status": status,
            "statusText": HTTPURLResponse.localizedString(forStatusCode: status),
            "headers": headers,
            "url": response.url?.absoluteString ?? urlString,
            "bodyBase64": data.base64EncodedString()
        ]
    }

    @concurrent
    private static func socketResponse(
        for request: URLRequest, socketPath: String
    ) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        guard let url = request.url, ["http", "https"].contains(url.scheme) else {
            throw URLError(.unsupportedURL)
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let marker = "\nTinycastSocketResponse:"
        var arguments = [
            "--disable", "--silent", "--globoff", "--noproxy", "*", "--compressed",
            "--max-time", "60", "--unix-socket", socketPath,
            "--request", request.httpMethod ?? "GET",
            "--write-out", marker + "{\"info\":%{json},\"headers\":%{header_json}}"
        ]
        for (name, value) in request.allHTTPHeaderFields ?? [:] {
            arguments += ["--header", value.isEmpty ? "\(name);" : "\(name): \(value)"]
        }
        if let body = request.httpBody {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700])
            let file = directory.appendingPathComponent("body")
            try body.write(to: file)
            arguments += ["--data-binary", "@\(file.path)"]
            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                arguments += ["--header", "Content-Type:"]
            }
        }
        if request.httpMethod == "HEAD" { arguments += ["--head"] }
        arguments += ["--url", url.absoluteString]
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let bytes = try await withTaskCancellationHandler {
            let exit = try process.runObservingExit()
            if Task.isCancelled, process.isRunning { process.terminate() }
            let bytes: Data = try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(
                        with: Result {
                            defer {
                                if process.isRunning { process.terminate() }
                                exit.wait()
                            }
                            let bytes = try output.fileHandleForReading.readToEnd() ?? Data()
                            exit.wait()
                            return bytes
                        })
                }
            }
            try Task.checkCancellation()
            guard process.terminationStatus == 0 else {
                if process.terminationStatus == 7 { throw FetchError.socketUnavailable(socketPath) }
                throw URLError(process.terminationStatus == 28 ? .timedOut : .cannotConnectToHost)
            }
            return bytes
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        guard let boundary = bytes.range(of: Data(marker.utf8), options: .backwards),
            let metadata = try JSONSerialization.jsonObject(with: bytes.suffix(from: boundary.upperBound))
                as? [String: Any],
            let info = metadata["info"] as? [String: Any], let status = info["http_code"] as? Int,
            let rawHeaders = metadata["headers"] as? [String: [String]]
        else { throw URLError(.badServerResponse) }
        let headers = rawHeaders.mapValues { $0.joined(separator: ", ") }
        guard
            let response = HTTPURLResponse(
                url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)
        else { throw URLError(.badServerResponse) }
        return (request.httpMethod == "HEAD" ? Data() : bytes.prefix(upTo: boundary.lowerBound), response)
    }
}

/// `ExtensionNodeShims` launches a child on the JS queue; `wait` collects it off that queue.
enum ExtensionAsyncProcess {
    enum ProcessError: LocalizedError {
        case notStarted

        var errorDescription: String? { "No running child process with that pid." }
    }

    /// Long enough for a child to flush and exit on SIGTERM, short enough not to outlive a run.
    private static let killGrace: DispatchTimeInterval = .seconds(2)

    struct Child: Sendable {
        let task: Process
        let exit: ProcessExit
        let output: ChildOutput

        init(task: Process, exit: ProcessExit, stdout: Pipe?, stderr: Pipe?) {
            self.task = task
            self.exit = exit
            output = ChildOutput(stdout: stdout, stderr: stderr)
        }

        /// A child filling the 64 KB pipe blocks before it can exit, so the drain comes first.
        func collect(timeout: Double?) -> [String: Any] {
            var watchdog: DispatchSourceTimer?
            if let timeout, timeout > 0 { watchdog = terminationWatchdog(after: timeout / 1000) }
            let (outData, errData) = output.drain()
            exit.wait()
            watchdog?.cancel()

            return [
                "stdout": outData.base64EncodedString(),
                "stderr": errData.base64EncodedString(),
                "status": Int(task.terminationStatus),
                "signal": task.terminationReason == .uncaughtSignal ? "SIGTERM" : NSNull()
            ]
        }

        fileprivate func terminationWatchdog(after seconds: Double) -> DispatchSourceTimer {
            let task = task
            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            timer.schedule(deadline: .now() + seconds)
            // A reaped child's pid can belong to someone else by now.
            timer.setEventHandler { if task.isRunning { task.terminate() } }
            timer.resume()
            return timer
        }

        /// Nobody will read or wait for it again: end its process group and release its pipes.
        fileprivate func abandon() {
            signalGroup(SIGTERM)
            output.close()
            let child = self
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + killGrace) {
                child.signalGroup(SIGKILL)
            }
        }

        /// `Process` makes each child a group leader, so the group reaches a shell's own children.
        private func signalGroup(_ signal: Int32) {
            guard task.isRunning else { return }
            let pid = task.processIdentifier
            if kill(-pid, signal) != 0 { kill(pid, signal) }
        }
    }

    /// `availableData` on a closed handle raises, so the last reader out closes an abandoned pair.
    final class ChildOutput: Sendable {
        private let stdout: Pipe?
        private let stderr: Pipe?
        private let state = Mutex((readers: 0, isClosed: false))

        init(stdout: Pipe?, stderr: Pipe?) {
            self.stdout = stdout
            self.stderr = stderr
        }

        /// The next chunk of fd 1 or 2, nil at EOF or once closed.
        func read(_ descriptor: Int) -> Data? {
            guard let pipe = descriptor == 2 ? stderr : stdout else { return nil }
            let data = whileOpen { pipe.fileHandleForReading.availableData }
            return data?.isEmpty == false ? data : nil
        }

        func drain() -> (Data, Data) {
            whileOpen {
                (
                    stdout?.fileHandleForReading.readDataToEndOfFile() ?? Data(),
                    stderr?.fileHandleForReading.readDataToEndOfFile() ?? Data()
                )
            } ?? (Data(), Data())
        }

        func close() {
            let closesNow = state.withLock { state in
                guard !state.isClosed else { return false }
                state.isClosed = true
                return state.readers == 0
            }
            if closesNow { closeHandles() }
        }

        private func whileOpen<Value>(_ body: () -> Value) -> Value? {
            let isOpen = state.withLock { state in
                guard !state.isClosed else { return false }
                state.readers += 1
                return true
            }
            guard isOpen else { return nil }
            defer {
                let closesNow = state.withLock { state in
                    state.readers -= 1
                    return state.isClosed && state.readers == 0
                }
                if closesNow { closeHandles() }
            }
            return body()
        }

        private func closeHandles() {
            try? stdout?.fileHandleForReading.close()
            try? stderr?.fileHandleForReading.close()
        }
    }

    private struct Entry {
        let child: Child
        let watchdog: DispatchSourceTimer?
        let owner: UUID
        var isClaimed = false
    }

    /// Started by `enqueue`, held until `wait` has collected it or its owner abandons it.
    private static let uncollected = Mutex<[Int32: Entry]>([:])

    /// An app bundle inherits no login shell, so a bare `brew` would otherwise fail.
    static func resolveExecutable(_ command: String) -> URL? {
        let fileManager = FileManager.default
        if command.contains("/") {
            let expanded = (command as NSString).expandingTildeInPath
            return fileManager.isExecutableFile(atPath: expanded)
                ? URL(fileURLWithPath: expanded) : nil
        }
        let search =
            (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
            + [
                "/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin",
                "/sbin"
            ]
        for directory in search {
            let candidate = (directory as NSString).appendingPathComponent(command)
            if fileManager.isExecutableFile(atPath: candidate) {
                return URL(fileURLWithPath: candidate)
            }
        }
        return nil
    }

    static func enqueue(_ child: Child, timeout: Double?, owner: UUID) {
        // Armed at launch: `wait` only starts once streaming output has ended.
        let watchdog = timeout.flatMap { $0 > 0 ? child.terminationWatchdog(after: $0 / 1000) : nil }
        uncollected.withLock {
            $0[child.task.processIdentifier] = Entry(child: child, watchdog: watchdog, owner: owner)
        }
    }

    /// Next chunk of fd 1 or 2, nil at EOF; `wait` then finds both pipes drained.
    static func read(_ arguments: [RenderValue]) async throws -> String? {
        guard let pid = arguments.first?.doubleValue.flatMap({ Int32(exactly: $0) }),
            let child = uncollected.withLock({ $0[pid]?.child })
        else { throw ProcessError.notStarted }
        let descriptor = arguments[safe: 1]?.doubleValue == 2 ? 2 : 1
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: child.output.read(descriptor)?.base64EncodedString())
            }
        }
    }

    static func wait(_ pid: RenderValue?) async throws -> [String: Any] {
        guard let pid = pid?.doubleValue.flatMap({ Int32(exactly: $0) }),
            let entry = uncollected.withLock({ table -> Entry? in
                guard var entry = table[pid], !entry.isClaimed else { return nil }
                entry.isClaimed = true
                table[pid] = entry
                return entry
            })
        else { throw ProcessError.notStarted }

        let child = entry.child
        let result = await withCheckedContinuation { continuation in
            // The drain blocks until the child closes its output, which can be minutes away.
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: child.collect(timeout: nil))
            }
        }
        entry.watchdog?.cancel()
        uncollected.withLock { if $0[pid]?.child.task === child.task { $0[pid] = nil } }
        return result
    }

    /// Ends every child `owner` started that is still running or unread when its context goes.
    static func abandon(owner: UUID) {
        let entries = uncollected.withLock { table in
            let owned = table.filter { $0.value.owner == owner }
            for pid in owned.keys { table[pid] = nil }
            return Array(owned.values)
        }
        for entry in entries {
            entry.watchdog?.cancel()
            entry.child.abandon()
        }
    }

    static func uncollectedChild(_ pid: Int32) -> Child? {
        uncollected.withLock { $0[pid]?.child }
    }
}
