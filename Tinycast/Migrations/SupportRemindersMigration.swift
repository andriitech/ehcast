import Foundation

/// Retires the support window: its preference, reminder file and settings.json key outlive it.
enum SupportRemindersMigration {
    static let settingsFileKey = "general.supportReminders"

    static func run(
        settingsFileEnabled: Bool, defaults: UserDefaults = .standard,
        applicationSupport: URL = AppPaths.applicationSupport(),
        settingsFile: URL = AppPaths.settingsFile()
    ) {
        defaults.removeObject(forKey: "supportReminders")
        defaults.removeObject(forKey: "hotkey.command:support")
        try? FileManager.default.removeItem(
            at: applicationSupport.appending(path: "support-reminder.json", directoryHint: .notDirectory))
        guard settingsFileEnabled, let data = try? Data(contentsOf: settingsFile),
            let migrated = migrated(data)
        else { return }
        try? migrated.write(to: settingsFile.resolvingSymlinksInPath(), options: .atomic)
    }

    /// Nil when the key is absent or the file has other problems, which the import must report.
    static func migrated(_ data: Data) -> Data? {
        guard let parsed = try? SettingsFileFormat.parse(data),
            parsed.issues == [.unknownSetting(settingsFileKey)]
        else { return nil }
        return SettingsFileFormat.render(parsed.values)
    }
}
