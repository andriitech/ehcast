import Foundation

/// Moves the preferences and OAuth tokens older releases kept in `extension-data/` to the Keychain.
enum ExtensionSecretsMigration {
    private struct Legacy: Decodable {
        var preferences: [String: ExtensionStorage.StoredValue]?
        var oauthTokens: [String: String]?
    }

    private static let movedKeys = ["preferences", "oauthTokens"]
    /// A byte scan first, so a launch after the move never parses a `Cache` of up to 10 MB.
    private static let markers = movedKeys.map { Data("\"\($0)\"".utf8) }

    static func run(
        directory: URL = ExtensionCatalog.storageDirectory(),
        secretStore: ExtensionSecretStore = .keychain
    ) {
        let files =
            (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        for file in files where file.pathExtension == "json" {
            migrate(file, secretStore: secretStore)
        }
    }

    /// Rewritten only once the Keychain holds its secrets, so a failure retries on the next launch.
    private static func migrate(_ file: URL, secretStore: ExtensionSecretStore) {
        guard let data = try? Data(contentsOf: file),
            markers.contains(where: { data.range(of: $0) != nil }),
            var json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            movedKeys.contains(where: { json[$0] != nil })
        else { return }
        let name = file.deletingPathExtension().lastPathComponent
        guard var secrets = try? secretStore.secrets(forFile: name) else { return }
        let legacy = try? JSONDecoder().decode(Legacy.self, from: data)
        secrets.preferences.merge(legacy?.preferences ?? [:]) { current, _ in current }
        secrets.oauthTokens.merge(legacy?.oauthTokens ?? [:]) { current, _ in current }
        guard (try? secretStore.save(secrets, forFile: name)) != nil else { return }
        for key in movedKeys { json.removeValue(forKey: key) }
        guard let rewritten = try? JSONSerialization.data(withJSONObject: json) else { return }
        try? rewritten.write(to: file, options: .atomic)
    }
}
