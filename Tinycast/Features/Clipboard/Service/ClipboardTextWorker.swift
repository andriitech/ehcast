import Foundation

/// Runs one `ClipboardTextHelper` per item, so Vision's allocations leave with the child process.
nonisolated enum ClipboardTextWorker {
    enum Failure: Error { case recognition, outputLimit }

    /// Mirrors `ClipboardTextExtractor.maximumTextBytes`: the helper is not in the app's module.
    private static let maximumOutputBytes = 32_000
    /// A screenshot's PNG runs to tens of megabytes; past this the helper is stopped and nothing lands.
    private static let maximumImageBytes = 256 * 1024 * 1024
    private static let readSize = 64 * 1024
    /// The read loop and the exit wait block, so they stay off the cooperative pool.
    private static let queue = DispatchQueue(
        label: "com.tinycast.clipboard-text", qos: .background, attributes: .concurrent)
    static let executable = Bundle.main.bundleURL.appendingPathComponent(
        "Contents/Helpers/ClipboardTextHelper")

    static func extract(_ item: ClipboardItem) async throws -> String {
        guard let path = item.imagePath ?? item.filePath else { return "" }
        let kind = item.kind == .image ? ClipboardFileKind.image : ClipboardFileKind.of(path: path)
        guard kind == .image || kind == .pdf else { return "" }
        return try await extract(at: URL(fileURLWithPath: path), isPDF: kind == .pdf, executable: executable)
    }

    static func extract(
        at url: URL, isPDF: Bool, executable: URL, timeout: Duration = .seconds(60)
    ) async throws -> String {
        try text(
            await run(
                executable, arguments: [isPDF ? "pdf" : "image", url.path], input: nil,
                outputLimit: maximumOutputBytes, timeout: timeout, priority: .background))
    }

    /// The HTML importer loads WebKit for the life of its process, so it only ever runs in a helper.
    static func plainText(
        fromHTML html: Data, executable: URL = executable, timeout: Duration = .seconds(15)
    ) async throws -> String {
        try text(
            await run(
                executable, arguments: ["html"], input: html,
                outputLimit: ClipboardStore.maxTextLength * 4, timeout: timeout, priority: .utility))
    }

    /// The copied image as PNG, or a throw if the board has moved past `changeCount`. A 5K TIFF read
    /// here would leave about 115 MB of the app's footprint behind, cached or freed but not returned.
    static func png(
        onPasteboard board: String, changeCount: Int, executable: URL = executable,
        timeout: Duration = .seconds(30)
    ) async throws -> Data {
        try await run(
            executable, arguments: ["pasteboard-image", board, String(changeCount)], input: nil,
            outputLimit: maximumImageBytes, timeout: timeout, priority: .utility)
    }

    /// TIFF bytes a drain took off the board, re-encoded as PNG where the decode can't stay resident.
    static func png(
        fromTIFF tiff: Data, executable: URL = executable, timeout: Duration = .seconds(30)
    ) async throws -> Data {
        try await run(
            executable, arguments: ["image-png"], input: tiff, outputLimit: maximumImageBytes,
            timeout: timeout, priority: .utility)
    }

    private static func text(_ data: Data) throws(Failure) -> String {
        guard let text = String(data: data, encoding: .utf8) else { throw .recognition }
        return text
    }

    private static func run(
        _ executable: URL, arguments: [String], input: Data?, outputLimit: Int, timeout: Duration,
        priority: QualityOfService
    ) async throws -> Data {
        try Task.checkCancellation()
        let process = Process()
        let output = Pipe()
        let inputPipe = input.map { _ in Pipe() }
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = inputPipe ?? FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.qualityOfService = priority
        // A helper that dies mid-write must fail the write, not SIGPIPE Ehcast.
        if let inputPipe, fcntl(inputPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != 0 {
            throw Failure.recognition
        }
        guard let exit = try? process.runObservingExit() else { throw Failure.recognition }
        // Cancellation can land between the check above and the launch, which nothing else catches.
        if Task.isCancelled { terminate(process) }
        if let input, let writer = inputPipe?.fileHandleForWriting {
            queue.async {
                try? writer.write(contentsOf: input)
                try? writer.close()
            }
        }
        let deadline = Task.detached(priority: .background) {
            do { try await Task.sleep(for: timeout) } catch { return }
            terminate(process)
        }
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async {
                    continuation.resume(
                        returning: collect(from: process, awaiting: exit, reading: output, limit: outputLimit))
                }
            }
        } onCancel: {
            terminate(process)
        }
        deadline.cancel()
        try Task.checkCancellation()
        return try result.get()
    }

    /// Blocking throughout, and the only place a helper is reaped: every exit runs the `defer`.
    private static func collect(
        from process: Process, awaiting exit: ProcessExit, reading output: Pipe, limit: Int
    ) -> Result<Data, Failure> {
        let reader = output.fileHandleForReading
        defer {
            terminate(process)
            exit.wait()
            try? reader.close()
        }
        var data = Data()
        do {
            // Each chunk is autoreleased, and this queue drains only when the block ends: unpooled, a
            // 30 MB PNG keeps another 30 MB of chunks alive until the read ends and in the footprint after.
            while try autoreleasepool(invoking: { () throws -> Bool in
                guard let chunk = try reader.read(upToCount: readSize), !chunk.isEmpty else { return false }
                data.append(chunk)
                return true
            }) {
                if data.count > limit { return .failure(.outputLimit) }
            }
        } catch {
            return .failure(.recognition)
        }
        exit.wait()
        guard process.terminationStatus == 0 else { return .failure(.recognition) }
        return .success(data)
    }

    /// `terminate()` traps on a process that never launched, so the state has to be asked first.
    private static func terminate(_ process: Process) {
        if process.isRunning { process.terminate() }
    }
}
