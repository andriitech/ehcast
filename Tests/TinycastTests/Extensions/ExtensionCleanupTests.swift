import Foundation
import Testing

@testable import Tinycast

final class ExtensionCleanupTests {
    private static let installed = "@acme/linear"
    private static let removed = "@acme/gone"
    private static let secrets = ExtensionSecretStore.Secrets(
        preferences: ["apiKey": .string("sk-CLEANUP-SECRET")],
        oauthTokens: ["acme": #"{"accessToken":"tok-CLEANUP"}"#])

    private let scratch: ScratchDirectory
    private let roots: ExtensionCleanup.Roots
    private let neighbour: ExtensionSecretStore

    init() throws {
        scratch = try ScratchDirectory("extension-cleanup")
        let suffix = UUID().uuidString
        roots = ExtensionCleanup.Roots(
            temp: try Self.directory("temp", in: scratch.url),
            support: try Self.directory("support", in: scratch.url),
            data: try Self.directory("data", in: scratch.url),
            secrets: ExtensionSecretStore(
                keychain: KeychainSecretStore(scope: "ExtensionCleanupTests-\(suffix)")))
        neighbour = ExtensionSecretStore(
            keychain: KeychainSecretStore(scope: "ExtensionCleanupTests-neighbour-\(suffix)"))
    }

    deinit {
        for store in [roots.secrets, neighbour] {
            for account in (try? store.accounts()) ?? [] {
                try? store.remove(account: account)
            }
        }
    }

    private static func directory(_ name: String, in parent: URL) throws -> URL {
        let url = parent.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func store(secretsOf name: String, in store: ExtensionSecretStore? = nil) throws {
        try (store ?? roots.secrets).save(Self.secrets, forFile: ExtensionCatalog.safeName(name))
    }

    private func writeDataFile(of name: String) throws -> URL {
        let url = roots.data.appending(path: "\(ExtensionCatalog.safeName(name)).json")
        try Data(#"{"localStorage":{}}"#.utf8).write(to: url)
        return url
    }

    private func storedSecrets(of name: String) throws -> ExtensionSecretStore.Secrets {
        try roots.secrets.secrets(forFile: ExtensionCatalog.safeName(name))
    }

    @Test func anOrphanedDataFileTakesItsKeychainItemWithIt() throws {
        let file = try writeDataFile(of: Self.removed)
        try store(secretsOf: Self.removed)

        let report = ExtensionCleanup.clean(installed: [], in: roots)

        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try storedSecrets(of: Self.removed).isEmpty)
        #expect(try roots.secrets.accounts().isEmpty)
        #expect(report.items == 2)
    }

    @Test func aKeychainItemWithNoDataFileIsStillAStray() throws {
        try store(secretsOf: Self.removed)

        #expect(ExtensionCleanup.reclaimable(installed: [], in: roots).items == 1)
        let report = ExtensionCleanup.clean(installed: [], in: roots)

        #expect(report.items == 1)
        #expect(try storedSecrets(of: Self.removed).isEmpty)
    }

    @Test func anInstalledExtensionKeepsItsSecrets() throws {
        let file = try writeDataFile(of: Self.installed)
        try store(secretsOf: Self.installed)
        try store(secretsOf: Self.removed)

        ExtensionCleanup.clean(installed: [Self.installed], in: roots)

        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(try storedSecrets(of: Self.installed) == Self.secrets)
        #expect(try storedSecrets(of: Self.removed).isEmpty)
    }

    @Test func measuringRemovesNothing() throws {
        try store(secretsOf: Self.removed)

        let report = ExtensionCleanup.reclaimable(installed: [], in: roots)

        #expect(report.items == 1)
        #expect(try storedSecrets(of: Self.removed) == Self.secrets)
    }

    @Test func theSweepNeverReachesAnotherKeychainScope() throws {
        try store(secretsOf: Self.removed, in: neighbour)

        let report = ExtensionCleanup.clean(installed: [], in: roots)

        #expect(report.isEmpty)
        #expect(try neighbour.secrets(forFile: ExtensionCatalog.safeName(Self.removed)) == Self.secrets)
    }
}
