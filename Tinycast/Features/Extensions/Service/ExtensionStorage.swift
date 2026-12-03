import Foundation
import OSLog

/// One small JSON file per extension, `LocalStorage` sealed; secrets go to `ExtensionSecretStore`.
@MainActor
final class ExtensionStorage {
    private struct Store: Codable {
        /// AES-GCM under the key in the extension's Keychain item.
        var sealedLocalStorage: Data?
        /// An older build's plaintext copy, kept until it is sealed so a Keychain failure loses nothing.
        var plaintextLocalStorage: [String: StoredValue]?
        /// Raycast's `Cache` is not secret and can reach 10 MB, so it stays plaintext.
        var caches: [String: [String: String]] = [:]
        /// A search-bar dropdown's `storeValue` pick — host UI state, so not `LocalStorage`.
        var accessoryValues: [String: String] = [:]

        enum CodingKeys: String, CodingKey {
            case sealedLocalStorage, plaintextLocalStorage = "localStorage", caches, accessoryValues
        }

        init() {}

        /// Each section decodes on its own: one absent key must not reset the whole file.
        init(from decoder: Decoder) throws {
            let store = try decoder.container(keyedBy: CodingKeys.self)
            sealedLocalStorage = try store.decodeIfPresent(Data.self, forKey: .sealedLocalStorage)
            plaintextLocalStorage =
                try store.decodeIfPresent([String: StoredValue].self, forKey: .plaintextLocalStorage)
            caches =
                try store.decodeIfPresent([String: [String: String]].self, forKey: .caches) ?? [:]
            accessoryValues =
                try store.decodeIfPresent([String: String].self, forKey: .accessoryValues) ?? [:]
        }
    }

    /// `LocalStorage` accepts strings, numbers and booleans and must return them with their type.
    enum StoredValue: Codable, Sendable, Equatable {
        case string(String)
        case number(Double)
        case bool(Bool)

        var jsonValue: Any {
            switch self {
            case .string(let value): return value
            case .number(let value): return value
            case .bool(let value): return value
            }
        }

        init?(renderValue: RenderValue) {
            switch renderValue {
            case .string(let value): self = .string(value)
            case .number(let value): self = .number(value)
            case .bool(let value): self = .bool(value)
            default: return nil
            }
        }

        init(preference: ExtensionPreferenceValue) {
            switch preference {
            case .string(let value): self = .string(value)
            case .number(let value): self = .number(value)
            case .bool(let value): self = .bool(value)
            case .application(let path): self = .string(path)
            }
        }

        var preferenceValue: ExtensionPreferenceValue {
            switch self {
            case .string(let value): return .string(value)
            case .number(let value): return .number(value)
            case .bool(let value): return .bool(value)
            }
        }
    }

    private static let logger = Logger(subsystem: "com.tinycast", category: "ExtensionStorage")

    private let directory: URL
    private let secretStore: ExtensionSecretStore
    private var stores: [String: Store] = [:]
    private var localStorages: [String: [String: StoredValue]] = [:]
    private var secrets: [String: ExtensionSecretStore.Secrets] = [:]
    /// Never written over: saving after a read failed would erase every key the item still holds.
    private var unreadableSecrets: Set<String> = []
    /// Writes are coalesced, so a busy `Cache` doesn't hit the disk per key.
    private var dirty: Set<String> = []
    private var dirtyLocalStorage: Set<String> = []
    private var dirtySecrets: Set<String> = []
    private var flushTask: Task<Void, Never>?

    init(directory: URL, secretStore: ExtensionSecretStore = .keychain) {
        self.directory = directory
        self.secretStore = secretStore
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    // MARK: - LocalStorage

    func localStorageValue(extension name: String, key: String) -> StoredValue? {
        localStorage(for: name)[key]
    }

    func allLocalStorage(extension name: String) -> [String: StoredValue] {
        localStorage(for: name)
    }

    func setLocalStorage(extension name: String, key: String, value: StoredValue) {
        mutateLocalStorage(name) { $0[key] = value }
    }

    func removeLocalStorage(extension name: String, key: String) {
        mutateLocalStorage(name) { $0.removeValue(forKey: key) }
    }

    func clearLocalStorage(extension name: String) {
        mutateLocalStorage(name) { $0.removeAll() }
    }

    // MARK: - Search-bar dropdowns

    func accessoryValue(extension name: String, key: String) -> String? {
        store(for: name).accessoryValues[key]
    }

    func setAccessoryValue(extension name: String, key: String, value: String) {
        mutate(name) { $0.accessoryValues[key] = value }
    }

    // MARK: - Form fields

    /// In the Keychain: the runtime can't tell a `Form.PasswordField` apart from the other fields.
    func formValues(extension name: String, command: String) -> [String: String] {
        secrets(for: name).formValues[command] ?? [:]
    }

    func setFormValues(extension name: String, command: String, values: [String: String]) {
        mutateSecrets(name) { $0.formValues[command, default: [:]].merge(values) { $1 } }
    }

    // MARK: - Cache

    func caches(extension name: String) -> [String: [String: String]] {
        store(for: name).caches
    }

    /// `nil` removes the key; a `nil` key clears the namespace.
    func setCache(extension name: String, namespace: String, key: String?, value: String?) {
        mutate(name) { store in
            guard let key else {
                store.caches[namespace] = [:]
                return
            }
            var bucket = store.caches[namespace] ?? [:]
            if let value { bucket[key] = value } else { bucket.removeValue(forKey: key) }
            store.caches[namespace] = bucket
        }
    }

    func clearCache(extension name: String, namespace: String) {
        mutate(name) { $0.caches[namespace] = [:] }
    }

    // MARK: - OAuth tokens

    func oauthTokens(extension name: String, provider: String) -> String? {
        secrets(for: name).oauthTokens[provider]
    }

    /// `nil` signs the provider out.
    func setOAuthTokens(extension name: String, provider: String, tokens: String?) {
        mutateSecrets(name) { $0.oauthTokens[provider] = tokens }
    }

    // MARK: - Preferences

    func preference(extension name: String, key: String) -> ExtensionPreferenceValue? {
        secrets(for: name).preferences[key]?.preferenceValue
    }

    func setPreference(extension name: String, key: String, value: ExtensionPreferenceValue?) {
        mutateSecrets(name) { secrets in
            secrets.preferences[key] = value.map(StoredValue.init(preference:))
        }
    }

    /// Manifest defaults overlaid with the user's — what `getPreferenceValues()` sees.
    func resolvedPreferences(
        extension name: String, schemas: [ExtensionPreferenceSchema]
    ) -> [String: ExtensionPreferenceValue] {
        var resolved: [String: ExtensionPreferenceValue] = [:]
        for schema in schemas {
            resolved[schema.name] = schema.runtimeValue(preference(extension: name, key: schema.name))
        }
        return resolved
    }

    /// A command with an unset required preference must not run.
    func missingRequiredPreferences(
        extension name: String, schemas: [ExtensionPreferenceSchema]
    ) -> [ExtensionPreferenceSchema] {
        schemas.filter { schema in
            guard schema.required else { return false }
            let value = preference(extension: name, key: schema.name) ?? schema.effectiveDefault
            if case .string(let text) = value { return text.isEmpty }
            return false
        }
    }

    func removeAll(extension name: String) {
        stores.removeValue(forKey: name)
        localStorages.removeValue(forKey: name)
        secrets.removeValue(forKey: name)
        unreadableSecrets.remove(name)
        dirty.remove(name)
        dirtyLocalStorage.remove(name)
        dirtySecrets.remove(name)
        try? FileManager.default.removeItem(at: fileURL(for: name))
        do {
            try secretStore.remove(forFile: fileName(for: name))
        } catch {
            Self.logger.error("Removing \(name, privacy: .public)'s Keychain item failed: \(error)")
        }
    }

    // MARK: - Persistence

    private func store(for name: String) -> Store {
        if let existing = stores[name] { return existing }
        let loaded =
            (try? Data(contentsOf: fileURL(for: name)))
            .flatMap { try? JSONDecoder().decode(Store.self, from: $0) } ?? Store()
        stores[name] = loaded
        return loaded
    }

    private func mutate(_ name: String, _ body: (inout Store) -> Void) {
        var current = store(for: name)
        body(&current)
        stores[name] = current
        dirty.insert(name)
        scheduleFlush()
    }

    private func localStorage(for name: String) -> [String: StoredValue] {
        if let existing = localStorages[name] { return existing }
        let store = store(for: name)
        var loaded = store.sealedLocalStorage.flatMap { secrets(for: name).openLocalStorage($0) } ?? [:]
        if let plaintext = store.plaintextLocalStorage {
            loaded.merge(plaintext) { sealed, _ in sealed }
            dirtyLocalStorage.insert(name)
            scheduleFlush()
        }
        localStorages[name] = loaded
        return loaded
    }

    private func mutateLocalStorage(_ name: String, _ body: (inout [String: StoredValue]) -> Void) {
        var current = localStorage(for: name)
        body(&current)
        localStorages[name] = current
        dirtyLocalStorage.insert(name)
        scheduleFlush()
    }

    private func secrets(for name: String) -> ExtensionSecretStore.Secrets {
        if let existing = secrets[name] { return existing }
        var loaded = ExtensionSecretStore.Secrets()
        do {
            loaded = try secretStore.secrets(forFile: fileName(for: name))
        } catch {
            unreadableSecrets.insert(name)
            Self.logger.error("Reading \(name, privacy: .public)'s Keychain item failed: \(error)")
        }
        secrets[name] = loaded
        return loaded
    }

    private func mutateSecrets(_ name: String, _ body: (inout ExtensionSecretStore.Secrets) -> Void) {
        var current = secrets(for: name)
        body(&current)
        secrets[name] = current
        dirtySecrets.insert(name)
        scheduleFlush()
    }

    private func scheduleFlush() {
        guard flushTask == nil else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            self?.flush()
        }
    }

    func flush() {
        flushTask?.cancel()
        flushTask = nil
        sealPendingLocalStorage()
        let pending = dirty
        dirty.removeAll()
        for name in pending {
            guard let store = stores[name], let data = try? JSONEncoder().encode(store) else { continue }
            try? data.write(to: fileURL(for: name), options: .atomic)
        }
        let pendingSecrets = dirtySecrets
        dirtySecrets.removeAll()
        for name in pendingSecrets where !unreadableSecrets.contains(name) {
            guard let value = secrets[name] else { continue }
            do {
                try secretStore.save(value, forFile: fileName(for: name))
            } catch {
                dirtySecrets.insert(name)
                Self.logger.error("Saving \(name, privacy: .public)'s Keychain item failed: \(error)")
            }
        }
    }

    /// Runs before the file writes, and saves a new key first, so no blob reaches disk unopenable.
    private func sealPendingLocalStorage() {
        let pending = dirtyLocalStorage
        dirtyLocalStorage.removeAll()
        for name in pending {
            guard let values = localStorages[name] else { continue }
            let saved = secrets(for: name)
            guard !unreadableSecrets.contains(name) else { continue }
            var store = store(for: name)
            if values.isEmpty {
                store.sealedLocalStorage = nil
                if saved.localStorageKey != nil {
                    secrets[name]?.localStorageKey = nil
                    dirtySecrets.insert(name)
                }
            } else {
                var keyed = saved
                do {
                    store.sealedLocalStorage = try keyed.sealLocalStorage(values)
                    if keyed != saved {
                        try secretStore.save(keyed, forFile: fileName(for: name))
                        secrets[name] = keyed
                        dirtySecrets.remove(name)
                    }
                } catch {
                    dirtyLocalStorage.insert(name)
                    Self.logger.error("Sealing \(name, privacy: .public)'s LocalStorage failed: \(error)")
                    continue
                }
            }
            store.plaintextLocalStorage = nil
            stores[name] = store
            dirty.insert(name)
        }
    }

    private func fileName(for name: String) -> String {
        ExtensionCatalog.safeName(name)
    }

    private func fileURL(for name: String) -> URL {
        directory.appendingPathComponent("\(fileName(for: name)).json")
    }
}
