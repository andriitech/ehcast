import Foundation

/// A store extension another Mac installed, waiting for this Mac's approval before any download.
struct PendingSyncedExtension: Codable, Hashable, Sendable, Identifiable {
    let name: String
    let handle: String

    var id: String { name }
}

/// The main app writes the queue and Settings the dismissals, so neither writes a stale copy back.
struct SyncedExtensionQueue: Sendable {
    private let queueFile: URL
    private let dismissedFile: URL

    init(directory: URL = AppPaths.applicationSupport()) {
        queueFile = directory.appending(path: "extension-sync-pending.json", directoryHint: .notDirectory)
        dismissedFile = directory.appending(path: "extension-sync-dismissed.json", directoryHint: .notDirectory)
    }

    /// What still waits for an answer on this Mac.
    func pending() -> [PendingSyncedExtension] {
        let dismissed = dismissed()
        return queued().filter { !dismissed.contains($0.name) }
    }

    /// Everything the main app holds, dismissed or not, so a later answer can still find it.
    func queued() -> [PendingSyncedExtension] {
        Self.read([PendingSyncedExtension].self, from: queueFile) ?? []
    }

    /// The main app's write: the whole queue, in a stable order.
    func record(_ queue: [PendingSyncedExtension]) {
        let sorted = queue.sorted { $0.name < $1.name }
        guard sorted != queued() else { return }
        Self.write(sorted, to: queueFile)
    }

    /// Settings' write: never installed here, whatever another Mac sends for it later.
    func dismiss(_ name: String) {
        var dismissed = dismissed()
        guard dismissed.insert(name).inserted else { return }
        Self.write(dismissed.sorted(), to: dismissedFile)
    }

    func dismissed() -> Set<String> {
        Set(Self.read([String].self, from: dismissedFile) ?? [])
    }

    /// The handle synced is a pointer into the store, so approval looks the listing up afresh.
    @MainActor
    func approve(
        _ entry: PendingSyncedExtension,
        lookup: (_ handle: String, _ name: String) async throws -> ExtensionListing?,
        install: (ExtensionListing) async throws -> Void
    ) async throws {
        guard let listing = try await lookup(entry.handle, entry.name), listing.name == entry.name else {
            throw ExtensionStoreError.notAnExtension
        }
        try await install(listing)
    }

    private static func read<Value: Decodable>(_ type: Value.Type, from url: URL) -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func write<Value: Encodable>(_ value: Value, to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
