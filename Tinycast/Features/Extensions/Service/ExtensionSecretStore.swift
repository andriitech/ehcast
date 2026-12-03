import CryptoKit
import Foundation

/// An extension's preferences and OAuth token sets: one Keychain item per extension, never on disk.
struct ExtensionSecretStore: Sendable {
    struct Secrets: Codable, Equatable, Sendable {
        var preferences: [String: ExtensionStorage.StoredValue] = [:]
        /// Each OAuth provider's token set, as the JSON the runtime wrote.
        var oauthTokens: [String: String] = [:]

        var isEmpty: Bool { preferences.isEmpty && oauthTokens.isEmpty }
    }

    static let keychain = ExtensionSecretStore(
        keychain: KeychainSecretStore(scope: "extension-secrets"))

    private let keychain: KeychainSecretStore

    init(keychain: KeychainSecretStore) {
        self.keychain = keychain
    }

    /// A failed read throws, so no caller writes over it; a garbled item reads as none.
    func secrets(forFile file: String) throws -> Secrets {
        guard let stored = try keychain.secret(for: Self.account(forFile: file)) else {
            return Secrets()
        }
        return (try? JSONDecoder().decode(Secrets.self, from: Data(stored.utf8))) ?? Secrets()
    }

    func save(_ secrets: Secrets, forFile file: String) throws {
        guard !secrets.isEmpty else { return try remove(forFile: file) }
        guard let encoded = String(bytes: try JSONEncoder().encode(secrets), encoding: .utf8) else {
            throw KeychainSecretStore.StoreError.invalidEncoding
        }
        try keychain.setSecret(encoded, for: Self.account(forFile: file))
    }

    func remove(forFile file: String) throws {
        try keychain.removeSecret(for: Self.account(forFile: file))
    }

    /// Every item there is; `account(forFile:)` is one-way, so a stray is found by elimination.
    func accounts() throws -> Set<UUID> {
        Set(try keychain.accounts())
    }

    func remove(account: UUID) throws {
        try keychain.removeSecret(for: account)
    }

    /// Hashed from the storage file's name, so the item and `extension-data/<file>.json` pair up.
    static func account(forFile file: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data("extension-data/\(file)".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(
            uuid: (
                bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
            ))
    }
}
