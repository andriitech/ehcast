import Foundation
import OSLog

/// One small JSON file per extension; preferences and OAuth tokens go to `ExtensionSecretStore`.
@MainActor
final class ExtensionStorage {
    private struct Store: Codable {
        var localStorage: [String: StoredValue] = [:]
        var caches: [String: [String: String]] = [:]
        /// A search-bar dropdown's `storeValue` pick — host UI state, so not `LocalStorage`.
        var accessoryValues: [String: String] = [:]
        /// Each command's `storeValue` form fields, as the JSON the runtime wrote.
        var formValues: [String: [String: String]] = [:]

        enum CodingKeys: String, CodingKey {
            case localStorage, caches, accessoryValues, formValues
        }

        init() {}

        /// Each section decodes on its own: one absent key must not reset the whole file.
        init(from decoder: Decoder) throws {
            let store = try decoder.container(keyedBy: CodingKeys.self)
            localStorage =
                try store.decodeIfPresent([String: StoredValue].self, forKey: .localStorage) ?? [:]
            caches =
                try store.decodeIfPresent([String: [String: String]].self, forKey: .caches) ?? [:]
            accessoryValues =
                try store.decodeIfPresent([String: String].self, forKey: .accessoryValues) ?? [:]
            formValues =
                try store.decodeIfPresent([String: [String: String]].self, forKey: .formValues) ?? [:]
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
    private var secrets: [String: ExtensionSecretStore.Secrets] = [:]
    /// Never written over: saving after a read failed would erase every key the item still holds.
    private var unreadableSecrets: Set<String> = []
    /// Writes are coalesced, so a busy `Cache` doesn't hit the disk per key.
    private var dirty: Set<String> = []
    private var dirtySecrets: Set<String> = []
    private var flushTask: Task<Void, Never>?

    init(directory: URL, secretStore: ExtensionSecretStore = .keychain) {
        self.directory = directory
        self.secretStore = secretStore
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    // MARK: - LocalStorage

    func localStorageValue(extension name: String, key: String) -> StoredValue? {
        store(for: name).localStorage[key]
    }

    func allLocalStorage(extension name: String) -> [String: StoredValue] {
        store(for: name).localStorage
    }

    func setLocalStorage(extension name: String, key: String, value: StoredValue) {
        mutate(name) { $0.localStorage[key] = value }
    }

    func removeLocalStorage(extension name: String, key: String) {
        mutate(name) { $0.localStorage.removeValue(forKey: key) }
    }

    func clearLocalStorage(extension name: String) {
        mutate(name) { $0.localStorage.removeAll() }
    }

    // MARK: - Search-bar dropdowns

    func accessoryValue(extension name: String, key: String) -> String? {
        store(for: name).accessoryValues[key]
    }

    func setAccessoryValue(extension name: String, key: String, value: String) {
        mutate(name) { $0.accessoryValues[key] = value }
    }

    // MARK: - Form fields

    func formValues(extension name: String, command: String) -> [String: String] {
        store(for: name).formValues[command] ?? [:]
    }

    func setFormValues(extension name: String, command: String, values: [String: String]) {
        mutate(name) { $0.formValues[command, default: [:]].merge(values) { $1 } }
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
        secrets.removeValue(forKey: name)
        unreadableSecrets.remove(name)
        dirty.remove(name)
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

    private func fileName(for name: String) -> String {
        ExtensionCatalog.safeName(name)
    }

    private func fileURL(for name: String) -> URL {
        directory.appendingPathComponent("\(fileName(for: name)).json")
    }
}
