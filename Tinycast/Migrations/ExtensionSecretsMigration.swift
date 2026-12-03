import Foundation

/// Moves the secrets older releases kept in plaintext `extension-data/` into the Keychain.
nonisolated enum ExtensionSecretsMigration {
    /// Each key on its own, so one garbled section can't take the others' values with it.
    private struct Legacy: Decodable {
        var preferences: [String: ExtensionStorage.StoredValue] = [:]
        var oauthTokens: [String: String] = [:]
        var formValues: [String: [String: String]] = [:]
        var localStorage: [String: ExtensionStorage.StoredValue] = [:]
        var sealedLocalStorage: Data?

        enum CodingKeys: String, CodingKey {
            case preferences, oauthTokens, formValues, localStorage, sealedLocalStorage
        }

        init(from decoder: Decoder) throws {
            let file = try decoder.container(keyedBy: CodingKeys.self)
            func section<T: Decodable>(_ key: CodingKeys) -> T? {
                try? file.decodeIfPresent(T.self, forKey: key)
            }
            preferences = section(.preferences) ?? [:]
            oauthTokens = section(.oauthTokens) ?? [:]
            formValues = section(.formValues) ?? [:]
            localStorage = section(.localStorage) ?? [:]
            sealedLocalStorage = section(.sealedLocalStorage)
        }
    }

    private static let movedKeys = ["preferences", "oauthTokens", "formValues", "localStorage"]
    /// A byte scan first, so a launch after the move never parses a `Cache` of up to 10 MB.
    private static let markers = movedKeys.map { Data("\"\($0)\"".utf8) }
    /// Hidden, so neither this listing nor `ExtensionCleanup` takes it for an extension's file.
    static let doneFileName = ".secrets-migrated.json"

    /// A downgrade or a restore can put plaintext back, so a file that changed is read again.
    struct Stamp: Codable, Equatable {
        var size: UInt64
        var modified: Date
    }

    /// Off the main actor, and awaited before extensions start, so none reads an unmigrated file.
    @concurrent
    static func run(
        directory: URL = ExtensionCatalog.storageDirectory(), secretStore: ExtensionSecretStore
    ) async {
        let doneURL = directory.appending(path: doneFileName)
        let done = (try? Data(contentsOf: doneURL))
            .flatMap { try? JSONDecoder().decode([String: Stamp].self, from: $0) } ?? [:]
        let files =
            (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        var clean: [String: Stamp] = [:]
        for file in files where file.pathExtension == "json" {
            let name = file.deletingPathExtension().lastPathComponent
            if let stamp = stamp(of: file), done[name] == stamp {
                clean[name] = stamp
            } else if migrate(file, named: name, secretStore: secretStore), let stamp = stamp(of: file) {
                clean[name] = stamp
            }
        }
        guard clean != done, let encoded = try? JSONEncoder().encode(clean) else { return }
        try? encoded.write(to: doneURL, options: .atomic)
    }

    static func stamp(of file: URL) -> Stamp? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path()),
            let size = (attributes[.size] as? NSNumber)?.uint64Value,
            let modified = attributes[.modificationDate] as? Date
        else { return nil }
        return Stamp(size: size, modified: modified)
    }

    /// True once nothing is left to move; false leaves the file to retry on the next launch.
    private static func migrate(_ file: URL, named name: String, secretStore: ExtensionSecretStore) -> Bool {
        guard let data = try? Data(contentsOf: file) else { return false }
        guard markers.contains(where: { data.range(of: $0) != nil }) else { return true }
        guard var json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            movedKeys.contains(where: { json[$0] != nil })
        else { return true }
        guard var secrets = try? secretStore.secrets(forFile: name) else { return false }
        let legacy = try? JSONDecoder().decode(Legacy.self, from: data)
        secrets.preferences.merge(legacy?.preferences ?? [:]) { current, _ in current }
        secrets.oauthTokens.merge(legacy?.oauthTokens ?? [:]) { current, _ in current }
        secrets.formValues.merge(legacy?.formValues ?? [:]) { current, old in
            current.merging(old) { kept, _ in kept }
        }
        var sealed: Data?
        if let plaintext = legacy?.localStorage, !plaintext.isEmpty {
            let current = legacy?.sealedLocalStorage.flatMap(secrets.openLocalStorage) ?? [:]
            guard let bytes = try? secrets.sealLocalStorage(current.merging(plaintext) { kept, _ in kept })
            else { return false }
            sealed = bytes
        }
        guard (try? secretStore.save(secrets, forFile: name)) != nil else { return false }
        for key in movedKeys { json.removeValue(forKey: key) }
        if let sealed { json["sealedLocalStorage"] = sealed.base64EncodedString() }
        guard let rewritten = try? JSONSerialization.data(withJSONObject: json) else { return false }
        return (try? rewritten.write(to: file, options: .atomic)) != nil
    }
}
