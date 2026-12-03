import Foundation

/// What syncing extensions needs of `ExtensionManager`, so a suite can hand it an installed set.
@MainActor
protocol ExtensionSyncHost: AnyObject {
    var isEnabled: Bool { get }
    var installed: [InstalledExtension] { get }
    var storeInstalled: [InstalledExtension] { get }
    var storage: ExtensionStorage { get }
    func extensionNamed(_ name: String) -> InstalledExtension?
    func uninstall(_ installedExtension: InstalledExtension) async
}

extension ExtensionManager: ExtensionSyncHost {}

/// Store extensions and plain preferences; an arrival waits for approval on this Mac, never installs.
@MainActor
final class ExtensionSyncSource: SyncSource {
    private struct Payload: Codable {
        let handle: String
        let preferences: [String: Preference]
    }

    private enum Preference: Codable, Equatable {
        case string(String), bool(Bool), number(Double)
    }

    private static let syncedKinds: Set<ExtensionPreferenceSchema.Kind> = [.textfield, .checkbox, .dropdown]

    let id = SyncSourceID.extensions
    private let manager: any ExtensionSyncHost
    private let queue: SyncedExtensionQueue

    init(manager: any ExtensionSyncHost, queue: SyncedExtensionQueue = SyncedExtensionQueue()) {
        self.manager = manager
        self.queue = queue
    }

    func observe() {
        _ = manager.isEnabled
        _ = manager.installed
    }

    /// Nil while any item is unreadable: left out, it would sync as removed; read, as cleared.
    func snapshot() async -> [String: String]? {
        guard manager.isEnabled else { return nil }
        let installed = manager.storeInstalled
        guard installed.allSatisfy(canReadPreferences(of:)) else { return nil }
        return SyncPayload.snapshot(
            Dictionary(uniqueKeysWithValues: installed.map { ($0.manifest.name, payload(of: $0)) }))
    }

    func payload(for key: String) async -> Data? {
        guard let installed = manager.storeInstalled.first(where: { $0.manifest.name == key }),
            canReadPreferences(of: installed)
        else { return nil }
        return SyncPayload.encode(payload(of: installed))
    }

    /// An arrival not installed here stays deferred, so its preferences land once it is approved.
    func apply(_ changes: SyncChanges) async -> Set<String> {
        guard manager.isEnabled else { return Set(changes.upserts.keys).union(changes.deletions) }
        var waiting = Dictionary(uniqueKeysWithValues: queue.queued().map { ($0.name, $0) })
        for key in changes.deletions {
            waiting[key] = nil
            guard let installed = manager.storeInstalled.first(where: { $0.manifest.name == key }) else {
                continue
            }
            await manager.uninstall(installed)
        }
        var deferred: Set<String> = []
        for (key, data) in changes.upserts {
            guard let payload = SyncPayload.decode(Payload.self, from: data) else { continue }
            guard let installed = manager.extensionNamed(key) else {
                waiting[key] = PendingSyncedExtension(name: key, handle: payload.handle)
                deferred.insert(key)
                continue
            }
            waiting[key] = nil
            guard canReadPreferences(of: installed) else {
                deferred.insert(key)
                continue
            }
            for schema in Self.syncedSchemas(of: installed) {
                let value = payload.preferences[schema.name].map(Self.value)
                if manager.storage.preference(extension: key, key: schema.name) != value {
                    manager.storage.setPreference(extension: key, key: schema.name, value: value)
                }
            }
        }
        queue.record(Array(waiting.values))
        return deferred
    }

    private func canReadPreferences(of installed: InstalledExtension) -> Bool {
        Self.syncedSchemas(of: installed).isEmpty
            || manager.storage.canReadSecrets(extension: installed.manifest.name)
    }

    private func payload(of installed: InstalledExtension) -> Payload {
        var preferences: [String: Preference] = [:]
        for schema in Self.syncedSchemas(of: installed) {
            switch manager.storage.preference(extension: installed.manifest.name, key: schema.name) {
            case .string(let value): preferences[schema.name] = .string(value)
            case .bool(let value): preferences[schema.name] = .bool(value)
            case .number(let value): preferences[schema.name] = .number(value)
            case .application, nil: break
            }
        }
        return Payload(handle: installed.manifest.storeHandle, preferences: preferences)
    }

    private static func syncedSchemas(of installed: InstalledExtension) -> [ExtensionPreferenceSchema] {
        (installed.manifest.preferences + installed.manifest.commands.flatMap(\.preferences))
            .filter { syncedKinds.contains($0.kind) }
    }

    private static func value(_ preference: Preference) -> ExtensionPreferenceValue {
        switch preference {
        case .string(let value): .string(value)
        case .bool(let value): .bool(value)
        case .number(let value): .number(value)
        }
    }
}
