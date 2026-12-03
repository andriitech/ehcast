import Foundation
import Testing

@testable import Tinycast

@MainActor
final class ExtensionSecretsMigrationTests {
    private struct LegacyFile: Encodable {
        var localStorage: [String: ExtensionStorage.StoredValue]?
        var caches: [String: [String: String]] = ["": ["issues": "plain-cache"]]
        var preferences: [String: ExtensionStorage.StoredValue]?
        var oauthTokens: [String: String]?
        var formValues: [String: [String: String]]?
    }

    private static let name = "@acme/linear"
    private static let file = ExtensionCatalog.safeName(name)
    private static let apiKey = "sk-LEGACY-SECRET-0b7a"
    private static let tokens = #"{"accessToken":"tok-LEGACY-SECRET-51c3"}"#
    private static let typedPassword = #""pw-LEGACY-SECRET-e09f""#

    private let scratch: ScratchDirectory
    private let secretStore: ExtensionSecretStore

    init() throws {
        scratch = try ScratchDirectory("extension-secrets-migration")
        secretStore = ExtensionSecretStore(
            keychain: KeychainSecretStore(scope: "ExtensionSecretsMigrationTests-\(UUID().uuidString)"))
    }

    isolated deinit {
        try? secretStore.remove(forFile: Self.file)
    }

    private var fileURL: URL { scratch.url.appending(path: "\(Self.file).json") }

    private func writeLegacyFile(_ legacy: LegacyFile) throws {
        try JSONEncoder().encode(legacy).write(to: fileURL)
    }

    private func legacyWithSecrets() -> LegacyFile {
        LegacyFile(
            localStorage: ["lastTeam": .string("plain-team"), "session": .string("ls-LEGACY-SECRET")],
            preferences: ["apiKey": .string(Self.apiKey), "showDone": .bool(true)],
            oauthTokens: ["linear": Self.tokens],
            formValues: ["login": ["password": Self.typedPassword]])
    }

    private func migrate() {
        ExtensionSecretsMigration.run(directory: scratch.url, secretStore: secretStore)
    }

    @Test func plaintextSecretsMoveToTheKeychain() throws {
        try writeLegacyFile(legacyWithSecrets())
        migrate()
        let disk = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(!disk.contains(Self.apiKey))
        #expect(!disk.contains("LEGACY-SECRET"))
        #expect(!disk.contains("plain-team"), "LocalStorage is sealed")
        #expect(disk.contains("plain-cache"), "the rest of the file survives")
        let stored = try secretStore.secrets(forFile: Self.file)
        #expect(stored.preferences == ["apiKey": .string(Self.apiKey), "showDone": .bool(true)])
        #expect(stored.oauthTokens == ["linear": Self.tokens])
        #expect(stored.formValues == ["login": ["password": Self.typedPassword]])
    }

    @Test func storageReadsWhatTheMigrationMoved() throws {
        try writeLegacyFile(legacyWithSecrets())
        migrate()
        let storage = ExtensionStorage(directory: scratch.url, secretStore: secretStore)
        #expect(storage.preference(extension: Self.name, key: "apiKey") == .string(Self.apiKey))
        #expect(storage.preference(extension: Self.name, key: "showDone") == .bool(true))
        #expect(storage.oauthTokens(extension: Self.name, provider: "linear") == Self.tokens)
        #expect(storage.localStorageValue(extension: Self.name, key: "lastTeam") == .string("plain-team"))
        #expect(storage.localStorageValue(extension: Self.name, key: "session") == .string("ls-LEGACY-SECRET"))
        #expect(storage.formValues(extension: Self.name, command: "login") == ["password": Self.typedPassword])
        #expect(storage.caches(extension: Self.name) == ["": ["issues": "plain-cache"]])
    }

    @Test func aSecondRunChangesNothing() throws {
        try writeLegacyFile(legacyWithSecrets())
        migrate()
        let fileAfterFirst = try Data(contentsOf: fileURL)
        let secretsAfterFirst = try secretStore.secrets(forFile: Self.file)
        migrate()
        #expect(try Data(contentsOf: fileURL) == fileAfterFirst)
        #expect(try secretStore.secrets(forFile: Self.file) == secretsAfterFirst)
    }

    /// The Keychain copy is the newer one: a launch that saved it may have failed to rewrite the file.
    @Test func aValueTheKeychainAlreadyHoldsWins() throws {
        var current = ExtensionSecretStore.Secrets()
        current.preferences["apiKey"] = .string("sk-CURRENT")
        current.formValues["login"] = ["password": #""pw-CURRENT""#]
        try secretStore.save(current, forFile: Self.file)
        try writeLegacyFile(legacyWithSecrets())
        migrate()
        let stored = try secretStore.secrets(forFile: Self.file)
        #expect(stored.preferences["apiKey"] == .string("sk-CURRENT"))
        #expect(stored.preferences["showDone"] == .bool(true))
        #expect(stored.oauthTokens == ["linear": Self.tokens])
        #expect(stored.formValues == ["login": ["password": #""pw-CURRENT""#]])
    }

    @Test func emptyLegacySectionsAreDroppedWithoutAKeychainItem() throws {
        try writeLegacyFile(LegacyFile(localStorage: [:], formValues: [:]))
        migrate()
        let disk = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(!disk.contains("localStorage"))
        #expect(!disk.contains("formValues"))
        #expect(disk.contains("plain-cache"))
        #expect(try secretStore.secrets(forFile: Self.file).isEmpty)
    }

    @Test func aFileWithoutSecretsIsLeftAsItWas() throws {
        try writeLegacyFile(LegacyFile())
        let before = try Data(contentsOf: fileURL)
        migrate()
        #expect(try Data(contentsOf: fileURL) == before)
        #expect(try secretStore.secrets(forFile: Self.file).isEmpty)
    }
}
