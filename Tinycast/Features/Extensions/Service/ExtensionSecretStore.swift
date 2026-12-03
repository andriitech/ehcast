import CryptoKit
import Foundation

/// The Keychain calls an `ExtensionSecretStore` makes, so a suite can stand in a locked one.
protocol ExtensionSecretItems: Sendable {
    func secret(for account: UUID) throws -> String?
    func setSecret(_ secret: String, for account: UUID) throws
    func removeSecret(for account: UUID) throws
    func accounts() throws -> [UUID]
}

extension KeychainSecretStore: ExtensionSecretItems {}

/// An extension's secrets and the key sealing its `LocalStorage`: one Keychain item per extension.
struct ExtensionSecretStore: Sendable {
    struct Secrets: Codable, Equatable, Sendable {
        var preferences: [String: ExtensionStorage.StoredValue] = [:]
        /// Each OAuth provider's token set, as the JSON the runtime wrote.
        var oauthTokens: [String: String] = [:]
        /// Each command's `storeValue` form fields, as the JSON the runtime wrote.
        var formValues: [String: [String: String]] = [:]
        /// `LocalStorage` can outgrow a Keychain item, so only its key lives here.
        var localStorageKey: Data?

        var isEmpty: Bool {
            preferences.isEmpty && oauthTokens.isEmpty && formValues.isEmpty && localStorageKey == nil
        }

        enum CodingKeys: String, CodingKey {
            case preferences, oauthTokens, formValues, localStorageKey
        }

        init(
            preferences: [String: ExtensionStorage.StoredValue] = [:],
            oauthTokens: [String: String] = [:],
            formValues: [String: [String: String]] = [:]
        ) {
            self.preferences = preferences
            self.oauthTokens = oauthTokens
            self.formValues = formValues
        }

        /// Each section decodes on its own, so an item an older build saved keeps what it holds.
        init(from decoder: Decoder) throws {
            let item = try decoder.container(keyedBy: CodingKeys.self)
            preferences =
                try item.decodeIfPresent(
                    [String: ExtensionStorage.StoredValue].self, forKey: .preferences) ?? [:]
            oauthTokens = try item.decodeIfPresent([String: String].self, forKey: .oauthTokens) ?? [:]
            formValues =
                try item.decodeIfPresent([String: [String: String]].self, forKey: .formValues) ?? [:]
            localStorageKey = try item.decodeIfPresent(Data.self, forKey: .localStorageKey)
        }

        /// Creates the key on first use: save these secrets before the sealed bytes reach the disk.
        mutating func sealLocalStorage(_ values: [String: ExtensionStorage.StoredValue]) throws -> Data {
            let key = localStorageKey.map { SymmetricKey(data: $0) } ?? SymmetricKey(size: .bits256)
            localStorageKey = key.withUnsafeBytes { Data($0) }
            guard let sealed = try AES.GCM.seal(JSONEncoder().encode(values), using: key).combined else {
                throw KeychainSecretStore.StoreError.invalidEncoding
            }
            return sealed
        }

        /// `nil` without the key that sealed it: a lost Keychain item leaves nothing to read.
        func openLocalStorage(_ sealed: Data) -> [String: ExtensionStorage.StoredValue]? {
            guard let localStorageKey,
                let box = try? AES.GCM.SealedBox(combined: sealed),
                let plain = try? AES.GCM.open(box, using: SymmetricKey(data: localStorageKey))
            else { return nil }
            return try? JSONDecoder().decode([String: ExtensionStorage.StoredValue].self, from: plain)
        }
    }

    /// The app's real items; a test host stops here, so no suite reaches a developer's own.
    static var keychain: ExtensionSecretStore {
        precondition(!isTestHost, "A suite passes an ExtensionSecretStore with a scope of its own")
        return ExtensionSecretStore(keychain: KeychainSecretStore(scope: "extension-secrets"))
    }

    private static let isTestHost =
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    private let keychain: any ExtensionSecretItems

    init(keychain: any ExtensionSecretItems) {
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
