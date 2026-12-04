import Foundation
import OSLog
import Security

/// One small JSON file per extension, `LocalStorage` sealed; secrets go to `ExtensionSecretStore`.
@MainActor
final class ExtensionStorage {
    private struct Store: Codable {
        /// AES-GCM under the key in the extension's Keychain item.
        var sealedLocalStorage: Data?
        /// An older build's plaintext copy, kept until sealed so a Keychain failure loses nothing.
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

    /// One namespace's keys, oldest write first, and the UTF-8 bytes of its keys and values.
    private struct CacheLedger {
        var keys: [String]
        var bytes: Int
    }

    /// Raycast's default `Cache` capacity; the runtime clamps to it and evicts before passing it.
    static let cacheCapacity = 10 * 1024 * 1024

    private typealias SecretsEdit = (inout ExtensionSecretStore.Secrets) -> Void
    private typealias LocalStorageEdit = (inout [String: StoredValue]) -> Void

    private static let logger = Logger(subsystem: "com.tinycast", category: "ExtensionStorage")

    private let directory: URL
    private let secretStore: ExtensionSecretStore
    /// Let go once no session of its extension is live, so an extension that ran isn't resident.
    private var stores: [String: Store] = [:]
    private var localStorages: [String: [String: StoredValue]] = [:]
    /// Built on a namespace's first write after its store loads, and dropped with the store.
    private var cacheLedgers: [String: [String: CacheLedger]] = [:]
    /// Only items that were read: saving one that failed would erase every key it still holds.
    private var secrets: [String: ExtensionSecretStore.Secrets] = [:]
    /// When each unreadable item last failed, so a locked Keychain isn't asked on every read.
    private var failedReads: [String: ContinuousClock.Instant] = [:]
    /// Turned down at a Keychain prompt: asked again only next launch, so the prompt can't nag.
    private var refusedReads: Set<String> = []
    /// Edits made while the item couldn't be read, replayed onto it once a read succeeds.
    private var deferredSecretEdits: [String: [SecretsEdit]] = [:]
    private var deferredLocalStorageEdits: [String: [LocalStorageEdit]] = [:]
    private let readRetryInterval: Duration
    /// Writes are coalesced, so a busy `Cache` doesn't hit the disk per key.
    private var dirty: Set<String> = []
    private var dirtyLocalStorage: Set<String> = []
    private var dirtySecrets: Set<String> = []
    private var flushTask: Task<Void, Never>?
    /// By session ID: a store one of these holds outlives another session's end.
    private var liveSessions: [String: String] = [:]

    init(directory: URL, secretStore: ExtensionSecretStore, readRetryInterval: Duration = .seconds(30)) {
        self.directory = directory
        self.secretStore = secretStore
        self.readRetryInterval = readRetryInterval
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// False while the extension's Keychain item can't be read; asking retries a failed read.
    func canReadSecrets(extension name: String) -> Bool {
        readSecrets(for: name) != nil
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

    /// `nil` removes the key; a `nil` key clears the namespace. Past capacity the oldest writes go.
    func setCache(extension name: String, namespace: String, key: String?, value: String?) {
        guard let key else { return clearCache(extension: name, namespace: namespace) }
        var ledger = takeCacheLedger(extension: name, namespace: namespace)
        mutate(name) { store in
            if let old = store.caches[namespace]?.removeValue(forKey: key) {
                ledger.keys.removeAll { $0 == key }
                ledger.bytes -= Self.cacheBytes(key, old)
            }
            guard let value else { return }
            store.caches[namespace, default: [:]][key] = value
            ledger.keys.append(key)
            ledger.bytes += Self.cacheBytes(key, value)
            Self.evict(from: &store.caches[namespace, default: [:]], ledger: &ledger, sparing: key)
        }
        cacheLedgers[name, default: [:]][namespace] = ledger
    }

    func clearCache(extension name: String, namespace: String) {
        cacheLedgers[name]?.removeValue(forKey: namespace)
        mutate(name) { $0.caches[namespace] = [:] }
    }

    /// Moved out of `cacheLedgers`, so appending to its keys doesn't copy them.
    private func takeCacheLedger(extension name: String, namespace: String) -> CacheLedger {
        if let ledger = cacheLedgers[name]?.removeValue(forKey: namespace) { return ledger }
        return Self.ledger(for: store(for: name).caches[namespace] ?? [:])
    }

    /// A file keeps no write order, so entries loaded from it count as older than any write since.
    private static func ledger(for bucket: [String: String]) -> CacheLedger {
        CacheLedger(
            keys: bucket.keys.sorted(),
            bytes: bucket.reduce(0) { $0 + cacheBytes($1.key, $1.value) })
    }

    private static func cacheBytes(_ key: String, _ value: String) -> Int {
        key.utf8.count + value.utf8.count
    }

    /// The newest write stays even when it alone is over capacity, as in the runtime.
    private static func evict(
        from bucket: inout [String: String], ledger: inout CacheLedger, sparing newest: String?
    ) {
        guard ledger.bytes > cacheCapacity else { return }
        var kept: [String] = []
        for key in ledger.keys {
            guard ledger.bytes > cacheCapacity, key != newest else {
                kept.append(key)
                continue
            }
            if let value = bucket.removeValue(forKey: key) { ledger.bytes -= cacheBytes(key, value) }
        }
        ledger.keys = kept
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
        cacheLedgers.removeValue(forKey: name)
        secrets.removeValue(forKey: name)
        failedReads.removeValue(forKey: name)
        refusedReads.remove(name)
        deferredSecretEdits.removeValue(forKey: name)
        deferredLocalStorageEdits.removeValue(forKey: name)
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
        var loaded =
            (try? Data(contentsOf: fileURL(for: name)))
            .flatMap { try? JSONDecoder().decode(Store.self, from: $0) } ?? Store()
        if trimOversizedCaches(&loaded, extension: name) {
            dirty.insert(name)
            scheduleFlush()
        }
        stores[name] = loaded
        return loaded
    }

    /// A file written before capacity was enforced can hold more than a namespace may keep.
    private func trimOversizedCaches(_ store: inout Store, extension name: String) -> Bool {
        var trimmed = false
        for (namespace, bucket) in store.caches {
            var ledger = Self.ledger(for: bucket)
            guard ledger.bytes > Self.cacheCapacity else { continue }
            Self.evict(from: &store.caches[namespace, default: [:]], ledger: &ledger, sparing: nil)
            cacheLedgers[name, default: [:]][namespace] = ledger
            trimmed = true
        }
        return trimmed
    }

    /// Edits in place: a copy of the store would copy every cache namespace on each write.
    private func mutate(_ name: String, _ body: (inout Store) -> Void) {
        _ = store(for: name)
        body(&stores[name, default: Store()])
        dirty.insert(name)
        scheduleFlush()
    }

    /// Uncached while the key can't be read, so the sealed values aren't replaced by an empty set.
    private func localStorage(for name: String) -> [String: StoredValue] {
        if let existing = localStorages[name] { return existing }
        let store = store(for: name)
        guard let secrets = readSecrets(for: name) else {
            var view = store.plaintextLocalStorage ?? [:]
            for edit in deferredLocalStorageEdits[name] ?? [] { edit(&view) }
            return view
        }
        var loaded = store.sealedLocalStorage.flatMap { secrets.openLocalStorage($0) } ?? [:]
        if let plaintext = store.plaintextLocalStorage {
            loaded.merge(plaintext) { sealed, _ in sealed }
            dirtyLocalStorage.insert(name)
            scheduleFlush()
        }
        if let edits = deferredLocalStorageEdits.removeValue(forKey: name) {
            for edit in edits { edit(&loaded) }
            dirtyLocalStorage.insert(name)
            scheduleFlush()
        }
        localStorages[name] = loaded
        return loaded
    }

    private func mutateLocalStorage(_ name: String, _ body: @escaping LocalStorageEdit) {
        guard readSecrets(for: name) != nil else {
            deferredLocalStorageEdits[name, default: []].append(body)
            Self.logger.error("Holding \(name, privacy: .public)'s LocalStorage edit until it can be read")
            return
        }
        var current = localStorage(for: name)
        body(&current)
        localStorages[name] = current
        dirtyLocalStorage.insert(name)
        scheduleFlush()
    }

    /// Unreadable, it is the held edits alone, so the extension still sees what the user entered.
    private func secrets(for name: String) -> ExtensionSecretStore.Secrets {
        if let readable = readSecrets(for: name) { return readable }
        var view = ExtensionSecretStore.Secrets()
        for edit in deferredSecretEdits[name] ?? [] { edit(&view) }
        return view
    }

    /// `nil` while the item can't be read; the first read that succeeds replays the held edits.
    private func readSecrets(for name: String) -> ExtensionSecretStore.Secrets? {
        if let existing = secrets[name] { return existing }
        guard !refusedReads.contains(name) else { return nil }
        if let failed = failedReads[name], ContinuousClock.now < failed + readRetryInterval { return nil }
        do {
            var loaded = try secretStore.secrets(forFile: fileName(for: name))
            failedReads.removeValue(forKey: name)
            if let edits = deferredSecretEdits.removeValue(forKey: name) {
                for edit in edits { edit(&loaded) }
                dirtySecrets.insert(name)
                scheduleFlush()
            }
            secrets[name] = loaded
            return loaded
        } catch {
            failedReads[name] = .now
            if case KeychainSecretStore.StoreError.keychain(let status) = error,
                status == errSecAuthFailed || status == errSecUserCanceled
            {
                refusedReads.insert(name)
            }
            Self.logger.error("Reading \(name, privacy: .public)'s Keychain item failed: \(error)")
            return nil
        }
    }

    private func mutateSecrets(_ name: String, _ body: @escaping SecretsEdit) {
        guard var current = readSecrets(for: name) else {
            deferredSecretEdits[name, default: []].append(body)
            Self.logger.error("Holding \(name, privacy: .public)'s Keychain edit until it can be read")
            return
        }
        body(&current)
        secrets[name] = current
        dirtySecrets.insert(name)
        scheduleFlush()
    }

    /// Write-behind keeps the stores: the session that wrote is still running.
    private func scheduleFlush() {
        guard flushTask == nil else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            self?.writePending()
        }
    }

    func beginSession(_ id: String, extension name: String) {
        liveSessions[id] = name
    }

    func endSession(_ id: String) {
        liveSessions.removeValue(forKey: id)
        flush()
    }

    /// Writes what is pending, then lets go of every clean store no live session holds.
    func flush() {
        writePending()
        releaseCleanStores()
    }

    /// One with a write still pending, a failed one included, stays until it reaches the disk.
    private func releaseCleanStores() {
        let held = Set(liveSessions.values)
        for name in Set(stores.keys).union(localStorages.keys)
        where !held.contains(name) && !dirty.contains(name) && !dirtyLocalStorage.contains(name) {
            stores.removeValue(forKey: name)
            localStorages.removeValue(forKey: name)
            cacheLedgers.removeValue(forKey: name)
        }
    }

    private func writePending() {
        for name in Set(deferredSecretEdits.keys).union(deferredLocalStorageEdits.keys) {
            _ = localStorage(for: name)
        }
        flushTask?.cancel()
        flushTask = nil
        sealPendingLocalStorage()
        let pending = dirty
        dirty.removeAll()
        for name in pending {
            guard let store = stores[name], let data = try? JSONEncoder().encode(store) else { continue }
            do {
                try data.write(to: fileURL(for: name), options: .atomic)
            } catch {
                dirty.insert(name)
                Self.logger.error("Writing \(name, privacy: .public)'s storage file failed: \(error)")
            }
        }
        let pendingSecrets = dirtySecrets
        dirtySecrets.removeAll()
        for name in pendingSecrets {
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
            guard let values = localStorages[name], let saved = secrets[name] else { continue }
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
