import Foundation

/// An import never grants trust to shell code: what is new or changed arrives gated and unbound.
extension SettingsBackup {
    struct ScreenedCommands {
        var backup: SettingsBackup
        /// New or changed commands: they ask before every run and keep no shortcut or alias.
        var gated: Set<UUID>
    }

    /// Only a command that runs exactly what `existing` already runs under its ID keeps its bindings.
    func screeningCustomCommands(against existing: [CustomCommand]) -> ScreenedCommands {
        guard let customCommands else { return ScreenedCommands(backup: self, gated: []) }
        let local = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var gated = Set<UUID>()
        var screened = self
        screened.customCommands = customCommands.map { incoming in
            var command = incoming
            if let current = local[incoming.id], current.runsSameCode(as: incoming) {
                // The file may add a gate the user lacks, but never lift one they set.
                command.requiresConfirmation = incoming.requiresConfirmation || current.requiresConfirmation
            } else {
                command.requiresConfirmation = true
                gated.insert(incoming.id)
            }
            return command
        }
        screened.hotkeys?.customCommands = hotkeys?.customCommands?.filter { rawID, _ in
            UUID(uuidString: rawID).map { !gated.contains($0) } ?? false
        }
        return ScreenedCommands(backup: screened, gated: gated)
    }

    /// Settings & Shortcuts applies after Custom Commands, so its aliases are screened separately.
    static func launcherAliases(
        _ aliases: [String: String], excluding gated: Set<UUID>
    ) -> [String: String] {
        aliases.filter { key, _ in
            CustomCommand.id(fromEntryID: key).map { !gated.contains($0) } ?? true
        }
    }

    /// What the import dialog says, built from the slice that will apply, never from a second read.
    struct CommandListing: Codable, Equatable, Sendable {
        var commands = 0
        var shortcuts = 0
        /// One line per command, so a long script cannot bury the rest.
        var lines: [String] = []
        var remaining = 0

        var isEmpty: Bool { commands == 0 && shortcuts == 0 }

        init(_ slice: SettingsBackup?, limit: Int = 6, width: Int = 120) {
            let listed = slice?.customCommands ?? []
            commands = listed.count
            shortcuts = slice?.hotkeys?.customCommands?.count ?? 0
            lines = listed.prefix(limit).map { command in
                let name = CommandExcerpt.visible(command.name, layout: .singleLine)
                let code = CommandExcerpt.visible(command.command, layout: .singleLine)
                return CommandExcerpt(shown: "\(name): \(code)", limit: width).text
            }
            remaining = max(listed.count - limit, 0)
        }
    }
}

extension CustomCommand {
    fileprivate func runsSameCode(as other: CustomCommand) -> Bool {
        command == other.command && workingDirectory == other.workingDirectory
            && loadsShellEnvironment == other.loadsShellEnvironment
    }
}
