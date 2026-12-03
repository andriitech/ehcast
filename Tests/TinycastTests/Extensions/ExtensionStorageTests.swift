import Foundation
import Testing

@testable import Tinycast

@MainActor
final class ExtensionStorageTests {
    private static let name = "@acme/linear"
    private static let apiKey = "sk-STORAGE-SECRET-4f1c"
    private static let tokens = #"{"accessToken":"tok-STORAGE-SECRET-9d2e","refreshToken":"rt-SECRET-77"}"#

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
        storage.flush()
    }

    private func diskContents() throws -> String {
        let files = try FileManager.default.contentsOfDirectory(
            at: scratch.url, includingPropertiesForKeys: nil)
        return try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
    }

    @Test func noPasswordOrOAuthTokenReachesTheJSONFile() throws {
        writeSecretsAndPlainState(to: storage())
        let disk = try diskContents()
        #expect(disk.contains("plain-team"), "the non-secret state is still written")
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

    @Test func everyExtensionHasItsOwnKeychainAccount() {
        let linear = ExtensionSecretStore.account(forFile: "acme-linear")
        #expect(linear == ExtensionSecretStore.account(forFile: "acme-linear"))
        #expect(linear != ExtensionSecretStore.account(forFile: "acme-github"))
    }
}
