import Foundation
import Security
import Testing

@testable import Tinycast

@MainActor
final class ExtensionStorageTests {
    private static let name = "@acme/linear"
    private static let apiKey = "sk-STORAGE-SECRET-4f1c"
    private static let tokens = #"{"accessToken":"tok-STORAGE-SECRET-9d2e","refreshToken":"rt-SECRET-77"}"#
    private static let typedPassword = #""pw-FORM-SECRET-3a8b""#
    private static let sessionToken = "ls-SESSION-SECRET-c41d"

    private let scratch: ScratchDirectory
    private let secretStore: ExtensionSecretStore

    init() throws {
        scratch = try ScratchDirectory("extension-storage")
        secretStore = ExtensionSecretStore(
            keychain: KeychainSecretStore(scope: "ExtensionStorageTests-\(UUID().uuidString)"))
    }

    isolated deinit {
        try? secretStore.remove(forFile: ExtensionCatalog.safeName(Self.name))
    }

    private func storage() -> ExtensionStorage {
        ExtensionStorage(directory: scratch.url, secretStore: secretStore)
    }

    private func writeSecretsAndPlainState(to storage: ExtensionStorage) {
        storage.setPreference(extension: Self.name, key: "apiKey", value: .string(Self.apiKey))
        storage.setPreference(extension: Self.name, key: "showDone", value: .bool(true))
        storage.setPreference(extension: Self.name, key: "limit", value: .number(25))
        storage.setOAuthTokens(extension: Self.name, provider: "linear", tokens: Self.tokens)
        storage.setLocalStorage(extension: Self.name, key: "lastTeam", value: .string("plain-team"))
        storage.setCache(extension: Self.name, namespace: "", key: "issues", value: "plain-cache")
        storage.flush()
    }

    private func fileURL(_ name: String = name) -> URL {
        scratch.url.appending(path: "\(ExtensionCatalog.safeName(name)).json")
    }

    private func diskContents() throws -> String {
        let files = try FileManager.default.contentsOfDirectory(
            at: scratch.url, includingPropertiesForKeys: nil)
        return try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
    }

    @Test func noPasswordOrOAuthTokenReachesTheJSONFile() throws {
        writeSecretsAndPlainState(to: storage())
        let disk = try diskContents()
        #expect(disk.contains("plain-cache"), "the non-secret state is still written")
        #expect(!disk.contains(Self.apiKey))
        #expect(!disk.contains("STORAGE-SECRET"))
        #expect(!disk.contains("rt-SECRET"))
        #expect(!disk.contains("apiKey"))
    }

    @Test func preferencesAndTokensRoundTripThroughTheKeychain() throws {
        writeSecretsAndPlainState(to: storage())
        let reopened = storage()
        #expect(reopened.preference(extension: Self.name, key: "apiKey") == .string(Self.apiKey))
        #expect(reopened.preference(extension: Self.name, key: "showDone") == .bool(true))
        #expect(reopened.preference(extension: Self.name, key: "limit") == .number(25))
        #expect(reopened.oauthTokens(extension: Self.name, provider: "linear") == Self.tokens)
        #expect(reopened.localStorageValue(extension: Self.name, key: "lastTeam") == .string("plain-team"))
        let stored = try secretStore.secrets(forFile: ExtensionCatalog.safeName(Self.name))
        #expect(stored.preferences["apiKey"] == .string(Self.apiKey))
        #expect(stored.oauthTokens["linear"] == Self.tokens)
    }

    @Test func clearingEverySecretDeletesTheKeychainItem() throws {
        let storage = storage()
        writeSecretsAndPlainState(to: storage)
        for key in ["apiKey", "showDone", "limit"] {
            storage.setPreference(extension: Self.name, key: key, value: nil)
        }
        storage.setOAuthTokens(extension: Self.name, provider: "linear", tokens: nil)
        storage.clearLocalStorage(extension: Self.name)
        storage.flush()
        #expect(try secretStore.secrets(forFile: ExtensionCatalog.safeName(Self.name)).isEmpty)
        #expect(self.storage().oauthTokens(extension: Self.name, provider: "linear") == nil)
    }

    @Test func uninstallingClearsTheKeychainItemAndTheFile() throws {
        let storage = storage()
        writeSecretsAndPlainState(to: storage)
        storage.removeAll(extension: Self.name)
        #expect(try secretStore.secrets(forFile: ExtensionCatalog.safeName(Self.name)).isEmpty)
        #expect(try diskContents().isEmpty)
        let reopened = self.storage()
        #expect(reopened.preference(extension: Self.name, key: "apiKey") == nil)
        #expect(reopened.oauthTokens(extension: Self.name, provider: "linear") == nil)
    }

    /// A write still waiting on the flush timer must not bring a removed extension's key back.
    @Test func uninstallingDropsAnUnflushedSecret() throws {
        let storage = storage()
        storage.setPreference(extension: Self.name, key: "apiKey", value: .string(Self.apiKey))
        storage.removeAll(extension: Self.name)
        storage.flush()
        #expect(try secretStore.secrets(forFile: ExtensionCatalog.safeName(Self.name)).isEmpty)
    }

    @Test func aStoredPasswordFieldNeverReachesTheJSONFile() throws {
        let storage = storage()
        storage.setFormValues(
            extension: Self.name, command: "login",
            values: ["password": Self.typedPassword, "team": #""plain-form""#])
        writeSecretsAndPlainState(to: storage)
        #expect(!(try diskContents()).contains("FORM-SECRET"))
        #expect(!(try diskContents()).contains("plain-form"), "the runtime can't tell which field it was")
        let reopened = self.storage()
        let values = reopened.formValues(extension: Self.name, command: "login")
        #expect(values == ["password": Self.typedPassword, "team": #""plain-form""#])
        #expect(reopened.formValues(extension: Self.name, command: "other").isEmpty)
    }

    @Test func localStorageIsSealedOnDiskAndRoundTrips() throws {
        let storage = storage()
        storage.setLocalStorage(extension: Self.name, key: "session", value: .string(Self.sessionToken))
        storage.setLocalStorage(extension: Self.name, key: "count", value: .number(3))
        storage.setLocalStorage(extension: Self.name, key: "pinned", value: .bool(false))
        writeSecretsAndPlainState(to: storage)
        let disk = try diskContents()
        #expect(!disk.contains("SESSION-SECRET"))
        #expect(!disk.contains("plain-team"))
        #expect(!disk.contains("session"))
        let reopened = self.storage()
        #expect(
            reopened.allLocalStorage(extension: Self.name) == [
                "session": .string(Self.sessionToken), "count": .number(3), "pinned": .bool(false),
                "lastTeam": .string("plain-team"),
            ])
        reopened.removeLocalStorage(extension: Self.name, key: "session")
        reopened.flush()
        #expect(self.storage().localStorageValue(extension: Self.name, key: "session") == nil)
        #expect(self.storage().localStorageValue(extension: Self.name, key: "count") == .number(3))
    }

    @Test func clearingLocalStorageDropsTheSealedCopy() throws {
        let storage = storage()
        writeSecretsAndPlainState(to: storage)
        storage.clearLocalStorage(extension: Self.name)
        storage.flush()
        #expect(!(try diskContents()).contains("sealedLocalStorage"))
        #expect(self.storage().allLocalStorage(extension: Self.name).isEmpty)
    }

    /// A file an older build wrote, read before the migration ran, is sealed at the next flush.
    @Test func plaintextLocalStorageIsSealedOnTheNextFlush() throws {
        let legacy = #"{"localStorage":{"session":{"string":{"_0":"\#(Self.sessionToken)"}}},"caches":{}}"#
        try Data(legacy.utf8).write(to: fileURL())
        let storage = storage()
        #expect(storage.localStorageValue(extension: Self.name, key: "session") == .string(Self.sessionToken))
        storage.flush()
        #expect(!(try diskContents()).contains("SESSION-SECRET"))
        #expect(
            self.storage().localStorageValue(extension: Self.name, key: "session")
                == .string(Self.sessionToken))
    }

    /// Without the key that sealed it the copy reads as empty, and the next write starts over.
    @Test func aLostKeychainItemLeavesLocalStorageEmptyNotBroken() throws {
        writeSecretsAndPlainState(to: storage())
        try secretStore.remove(forFile: ExtensionCatalog.safeName(Self.name))
        let reopened = storage()
        #expect(reopened.allLocalStorage(extension: Self.name).isEmpty)
        reopened.setLocalStorage(extension: Self.name, key: "fresh", value: .string("again"))
        reopened.flush()
        #expect(self.storage().allLocalStorage(extension: Self.name) == ["fresh": .string("again")])
    }

    private func lockedStorage(
        _ items: LockableSecretItems, retryingAfter interval: Duration = .zero
    ) -> ExtensionStorage {
        ExtensionStorage(
            directory: scratch.url, secretStore: ExtensionSecretStore(keychain: items),
            readRetryInterval: interval)
    }

    @Test func anEditWhileTheItemIsLockedIsHeldNotSavedOverIt() throws {
        let items = LockableSecretItems()
        let file = ExtensionCatalog.safeName(Self.name)
        try ExtensionSecretStore(keychain: items).save(
            .init(preferences: ["apiKey": .string(Self.apiKey)]), forFile: file)
        items.isLocked = true
        let storage = lockedStorage(items)

        #expect(!storage.canReadSecrets(extension: Self.name))
        storage.setPreference(extension: Self.name, key: "limit", value: .number(25))
        storage.flush()
        #expect(storage.preference(extension: Self.name, key: "limit") == .number(25))

        items.isLocked = false
        #expect(storage.canReadSecrets(extension: Self.name))
        storage.flush()
        let saved = try ExtensionSecretStore(keychain: items).secrets(forFile: file)
        #expect(saved.preferences == ["apiKey": .string(Self.apiKey), "limit": .number(25)])
    }

    @Test func aLocalStorageEditWhileLockedKeepsTheSealedValues() throws {
        let items = LockableSecretItems()
        let first = lockedStorage(items)
        first.setLocalStorage(extension: Self.name, key: "lastTeam", value: .string("core"))
        first.flush()
        items.isLocked = true
        let storage = lockedStorage(items)

        storage.setLocalStorage(extension: Self.name, key: "draft", value: .string("held"))
        storage.flush()
        #expect(storage.localStorageValue(extension: Self.name, key: "draft") == .string("held"))

        items.isLocked = false
        storage.flush()
        #expect(
            lockedStorage(items).allLocalStorage(extension: Self.name)
                == ["lastTeam": .string("core"), "draft": .string("held")])
    }

    @Test func aLockedItemIsAskedAgainOnlyAfterTheRetryInterval() {
        let items = LockableSecretItems()
        items.isLocked = true
        let storage = lockedStorage(items, retryingAfter: .seconds(3600))

        _ = storage.preference(extension: Self.name, key: "apiKey")
        _ = storage.preference(extension: Self.name, key: "limit")
        #expect(!storage.canReadSecrets(extension: Self.name))
        #expect(items.reads == 1)
    }

    @Test func aRefusedPromptIsNotAskedAgainThisLaunch() {
        let items = LockableSecretItems()
        items.isLocked = true
        items.failure = errSecUserCanceled
        let storage = lockedStorage(items)

        storage.setPreference(extension: Self.name, key: "limit", value: .number(25))
        items.isLocked = false
        #expect(!storage.canReadSecrets(extension: Self.name))
        storage.flush()
        #expect(items.reads == 1)
        #expect(storage.preference(extension: Self.name, key: "limit") == .number(25))
    }

    private static let quarterOfCapacity = ExtensionStorage.cacheCapacity / 4

    private func setQuarter(_ storage: ExtensionStorage, _ key: String, namespace: String = "") {
        let value = String(repeating: "x", count: Self.quarterOfCapacity - key.utf8.count)
        storage.setCache(extension: Self.name, namespace: namespace, key: key, value: value)
    }

    @Test func writingPastCapacityEvictsTheOldestEntries() {
        let storage = storage()
        for key in ["a", "b", "c", "d"] { setQuarter(storage, key) }
        setQuarter(storage, "a")
        setQuarter(storage, "e")
        setQuarter(storage, "f", namespace: "other")
        #expect(storage.caches(extension: Self.name)[""]?.keys.sorted() == ["a", "c", "d", "e"])
        #expect(storage.caches(extension: Self.name)["other"]?.keys.sorted() == ["f"])
        storage.flush()
        #expect(self.storage().caches(extension: Self.name)[""]?.keys.sorted() == ["a", "c", "d", "e"])
    }

    @Test func anEntryOverCapacityStaysAlone() {
        let storage = storage()
        setQuarter(storage, "small")
        let huge = String(repeating: "x", count: ExtensionStorage.cacheCapacity + 1)
        storage.setCache(extension: Self.name, namespace: "", key: "huge", value: huge)
        #expect(storage.caches(extension: Self.name)[""]?.keys.sorted() == ["huge"])
    }

    @Test func anOversizedFileIsTrimmedOnLoad() throws {
        let value = String(repeating: "x", count: Self.quarterOfCapacity)
        let entries = Dictionary(uniqueKeysWithValues: (0..<6).map { ("k\($0)", value) })
        let file = try JSONSerialization.data(withJSONObject: ["caches": ["": entries]])
        try file.write(to: fileURL())
        let storage = storage()
        #expect(storage.caches(extension: Self.name)[""]?.count == 3)
        storage.flush()
        let onDisk = try JSONSerialization.jsonObject(with: Data(contentsOf: fileURL())) as? [String: Any]
        #expect((onDisk?["caches"] as? [String: [String: String]])?[""]?.count == 3)
    }

    /// Changes the cache on disk behind the storage's back, to tell a resident store from a reread.
    private func replaceCacheOnDisk(with value: String, extension name: String = name) throws {
        let data = try Data(contentsOf: fileURL(name))
        var file = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        file["caches"] = ["": ["issues": value]]
        try JSONSerialization.data(withJSONObject: file).write(to: fileURL(name))
    }

    @Test func aStoreIsNotResidentOnceItsSessionFlushes() throws {
        let storage = storage()
        writeSecretsAndPlainState(to: storage)
        storage.setAccessoryValue(extension: Self.name, key: "filter", value: "active")
        storage.flush()
        try replaceCacheOnDisk(with: "written-elsewhere")
        #expect(storage.caches(extension: Self.name) == ["": ["issues": "written-elsewhere"]])
        #expect(storage.localStorageValue(extension: Self.name, key: "lastTeam") == .string("plain-team"))
        #expect(storage.accessoryValue(extension: Self.name, key: "filter") == "active")
    }

    @Test func aStoreStaysResidentUntilTheLastSessionOfItsExtensionEnds() throws {
        let storage = storage()
        storage.beginSession("palette", extension: Self.name)
        storage.beginSession("menu-bar", extension: Self.name)
        storage.setCache(extension: Self.name, namespace: "", key: "issues", value: "in-session")
        storage.endSession("menu-bar")
        try replaceCacheOnDisk(with: "written-elsewhere")
        #expect(storage.caches(extension: Self.name) == ["": ["issues": "in-session"]])
        storage.endSession("palette")
        try replaceCacheOnDisk(with: "written-elsewhere")
        #expect(storage.caches(extension: Self.name) == ["": ["issues": "written-elsewhere"]])
    }

    @Test func anotherExtensionsSessionEndingLetsGoOfOnlyItsOwnStore() throws {
        let other = "@acme/github"
        defer { try? secretStore.remove(forFile: ExtensionCatalog.safeName(other)) }
        let storage = storage()
        storage.beginSession("palette", extension: Self.name)
        storage.beginSession("menu-bar", extension: other)
        storage.setCache(extension: Self.name, namespace: "", key: "issues", value: "in-session")
        storage.setCache(extension: other, namespace: "", key: "issues", value: "in-session")
        storage.endSession("menu-bar")
        try replaceCacheOnDisk(with: "written-elsewhere")
        try replaceCacheOnDisk(with: "written-elsewhere", extension: other)
        #expect(storage.caches(extension: Self.name) == ["": ["issues": "in-session"]])
        #expect(storage.caches(extension: other) == ["": ["issues": "written-elsewhere"]])
    }

    @Test func aWriteBehindFlushKeepsTheStoreResident() async throws {
        let storage = storage()
        storage.setCache(extension: Self.name, namespace: "", key: "issues", value: "in-session")
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: fileURL().path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        try replaceCacheOnDisk(with: "written-elsewhere")
        #expect(storage.caches(extension: Self.name) == ["": ["issues": "in-session"]])
    }

    @Test func everyExtensionHasItsOwnKeychainAccount() {
        let linear = ExtensionSecretStore.account(forFile: "acme-linear")
        #expect(linear == ExtensionSecretStore.account(forFile: "acme-linear"))
        #expect(linear != ExtensionSecretStore.account(forFile: "acme-github"))
    }
}
