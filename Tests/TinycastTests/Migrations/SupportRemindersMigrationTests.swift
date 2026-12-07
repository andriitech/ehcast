import Foundation
import Testing

@testable import Tinycast

@MainActor
final class SupportRemindersMigrationTests {
    private let scratch: ScratchDirectory
    private let scratchDefaults: ScratchDefaults

    init() throws {
        scratch = try ScratchDirectory("support-reminders-migration")
        scratchDefaults = try ScratchDefaults("support-reminders-migration")
    }

    private var settingsFile: URL { scratch.url.appending(path: "settings.json") }

    private func run(settingsFileEnabled: Bool) {
        SupportRemindersMigration.run(
            settingsFileEnabled: settingsFileEnabled, defaults: scratchDefaults.defaults,
            applicationSupport: scratch.url, settingsFile: settingsFile)
    }

    @Test func removesThePreferenceTheHotkeyAndTheReminderFileAndNothingElse() throws {
        let defaults = scratchDefaults.defaults
        defaults.set(false, forKey: "supportReminders")
        defaults.set("bound", forKey: "hotkey.command:support")
        defaults.set("bound", forKey: "hotkey.command:about")
        let reminder = scratch.url.appending(path: "support-reminder.json")
        try Data("{}".utf8).write(to: reminder)

        run(settingsFileEnabled: false)
        run(settingsFileEnabled: false)

        #expect(defaults.object(forKey: "supportReminders") == nil)
        #expect(defaults.object(forKey: "hotkey.command:support") == nil)
        #expect(defaults.string(forKey: "hotkey.command:about") == "bound")
        #expect(!FileManager.default.fileExists(atPath: reminder.path))
    }

    @Test func stripsTheRetiredKeyFromSettingsJSONAndKeepsEveryOtherValue() throws {
        let original = Data(
            #"{"general":{"automaticallyCheckForUpdates":false,"supportReminders":false}}"#.utf8)
        try original.write(to: settingsFile)

        run(settingsFileEnabled: true)

        let migrated = try SettingsFileFormat.parse(try Data(contentsOf: settingsFile))
        #expect(migrated.issues.isEmpty)
        #expect(migrated.values == (try SettingsFileFormat.parse(original)).values)
    }

    /// The import still has to report those, so the file is left for it untouched.
    @Test func leavesAFileWithOtherProblemsOrTheMirrorOffAlone() throws {
        let otherProblem = Data(#"{"general":{"supportReminders":false,"misspelt":true}}"#.utf8)
        #expect(SupportRemindersMigration.migrated(otherProblem) == nil)

        let clean = Data(#"{"general":{"supportReminders":false}}"#.utf8)
        try clean.write(to: settingsFile)
        run(settingsFileEnabled: false)
        #expect(try Data(contentsOf: settingsFile) == clean)
    }
}
