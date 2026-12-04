import Foundation

/// Drained as it arrives, so a child never blocks on a full pipe; the lock spans both queues.
nonisolated final class PipeDrain: @unchecked Sendable {
    /// A descendant the child left running can hold the pipe open long after the child exits.
    static let endGrace: DispatchTimeInterval = .seconds(2)

    private let handle: FileHandle
    private let limit: Int
    private let lock = NSLock()
    private var data = Data()
    private var closed = false
    private var onEnd: (@Sendable (Data) -> Void)?

    /// Keeps only the last `limit` bytes, which is where a tool puts its error.
    init(_ pipe: Pipe, keepingLast limit: Int = .max) {
        handle = pipe.fileHandleForReading
        self.limit = limit
        handle.readabilityHandler = { [self] handle in drain(handle) }
    }

    /// Calls back once with the output, at end of file or `endGrace` from now, whichever is first.
    func finish(_ completion: @escaping @Sendable (Data) -> Void) {
        let ended: Data? = lock.withLock {
            if closed { return data }
            onEnd = completion
            return nil
        }
        if let ended {
            completion(ended)
            return
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.endGrace) { [self] in end() }
    }

    /// For a child that never launched, whose pipe will never reach end of file.
    func close() {
        lock.withLock { closeLocked() }
    }

    private func drain(_ handle: FileHandle) {
        let reachedEnd = lock.withLock {
            // A call can still land after `close()`; reading nothing then keeps the output final.
            guard !closed else { return false }
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return true }
            data.append(chunk)
            if data.count > limit { data.removeSubrange(data.startIndex..<(data.endIndex - limit)) }
            return false
        }
        if reachedEnd { end() }
    }

    private func end() {
        let (completion, output) = lock.withLock {
            closeLocked()
            defer { onEnd = nil }
            return (onEnd, data)
        }
        completion?(output)
    }

    private func closeLocked() {
        guard !closed else { return }
        closed = true
        handle.readabilityHandler = nil
        try? handle.close()
    }
}
