import Foundation

struct InstalledExtension: Sendable, Hashable, Identifiable {
    let manifest: ExtensionManifest
    let directory: URL
    /// Read by `scan`, off the main actor, so publishing launcher rows never touches the disk.
    var installedAt: Date?

    var id: String { manifest.name }
    var title: String { manifest.title }

    var commandEntryIDs: [String] {
        manifest.commands.map {
            ExtensionCommandRef(extensionName: manifest.name, commandName: $0.name).entryID
        }
    }

    /// Assets usually live in `assets/`, but a few manifests point at the extension root.
    var iconPath: String? {
        guard let icon = manifest.icon else { return nil }
        return containedFile(
            among: [
                directory.appendingPathComponent("assets").appendingPathComponent(icon),
                directory.appendingPathComponent(icon)
            ])
    }

    func commandIconPath(_ command: ExtensionCommand) -> String? {
        guard let icon = command.icon else { return nil }
        return containedFile(
            among: [directory.appendingPathComponent("assets").appendingPathComponent(icon)])
    }

    /// The manifest is untrusted, so an icon that resolves outside the extension is no icon.
    private func containedFile(among candidates: [URL]) -> String? {
        candidates.first {
            ExtensionCatalog.isInside($0, of: directory)
                && FileManager.default.fileExists(atPath: $0.path)
        }?.path
    }

    var assetsPath: String { directory.appendingPathComponent("assets").path }

    func bundleURL(for command: ExtensionCommand) -> URL? {
        let url = directory.appendingPathComponent("\(command.name).js")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func command(named name: String) -> ExtensionCommand? {
        manifest.commands.first { $0.name == name }
    }
}

struct ExtensionCommandRef: Codable, Sendable, Hashable {
    let extensionName: String
    let commandName: String

    /// The `AppEntry.id` an extension command is surfaced under.
    var entryID: String { "extension:\(extensionName)/\(commandName)" }

    init(extensionName: String, commandName: String) {
        self.extensionName = extensionName
        self.commandName = commandName
    }

    init?(entryID: String) {
        guard entryID.hasPrefix("extension:") else { return nil }
        let body = entryID.dropFirst("extension:".count)
        guard let slash = body.lastIndex(of: "/") else { return nil }
        extensionName = String(body[body.startIndex..<slash])
        commandName = String(body[body.index(after: slash)...])
    }
}

/// Finds and installs extensions, stored in Raycast's own layout so a built one imports as-is.
enum ExtensionCatalog {
    /// Keyed by bundle id, so a Debug build never shares installs with a release channel.
    static func extensionsDirectory() -> URL {
        supportDirectory().appendingPathComponent("extensions", isDirectory: true)
    }

    static func storageDirectory() -> URL {
        supportDirectory().appendingPathComponent("extension-data", isDirectory: true)
    }

    /// Outside `extension-data`, whose every file the cleanup sweep reads as one extension's own.
    static func commandMetadataFile() -> URL {
        supportDirectory().appendingPathComponent("extension-commands.json", isDirectory: false)
    }

    /// Outside the directories the cleanup sweep reads, like `commandMetadataFile`.
    static func storeVersionsFile() -> URL {
        supportDirectory().appendingPathComponent("extension-versions.json", isDirectory: false)
    }

    /// Per-extension `environment.supportPath` — an extension's own scratch directory.
    static func supportPath(for name: String, in root: URL = ExtensionCatalog.supportRoot()) -> URL {
        root.appendingPathComponent(safeName(name), isDirectory: true)
    }

    static func supportRoot() -> URL {
        supportDirectory().appendingPathComponent("extension-support", isDirectory: true)
    }

    /// npm-style names flattened to one path segment; a second copy that drifts orphans every file.
    static func safeName(_ name: String) -> String {
        name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "@", with: "")
    }

    private static func supportDirectory() -> URL {
        let base =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? FileManager.default.homeDirectoryForCurrentUser
        let bundleID = Bundle.main.bundleIdentifier ?? "com.abueammar.tinycast"
        return base.appendingPathComponent(bundleID, isDirectory: true)
    }

    /// `raycast-x` is Beta v2; both roots can exist, and switching leaves the other one empty.
    static func raycastExtensionRoots() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ["raycast", "raycast-x"].map {
            home.appendingPathComponent(".config/\($0)/extensions", isDirectory: true)
        }
    }

    /// The first root holding anything, so an empty channel never reads as not installed.
    static func raycastExtensionsDirectory() -> URL? {
        raycastExtensionRoots().first { root in
            let entries = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            return !(entries ?? []).isEmpty
        }
    }

    /// An unreadable or half-written directory is skipped rather than failing the whole scan.
    nonisolated static func scan() -> [InstalledExtension] {
        let root = extensionsDirectory()
        let entries =
            (try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [.isDirectoryKey, .addedToDirectoryDateKey],
                options: [.skipsHiddenFiles])) ?? []
        return
            entries
            .compactMap { directory -> InstalledExtension? in
                try? restoreExecutablePermissions(in: directory)
                guard let manifest = try? ExtensionManifest.load(directory: directory),
                    manifest.supportsMacOS
                else { return nil }
                let added = try? directory.resourceValues(forKeys: [.addedToDirectoryDateKey])
                return InstalledExtension(
                    manifest: manifest, directory: directory, installedAt: added?.addedToDirectoryDate)
            }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// GitHub's raw-file downloads lose mode bits, so restore runnable helper assets by content.
    nonisolated static func restoreExecutablePermissions(in directory: URL) throws {
        let fileManager = FileManager.default
        let assets = directory.appendingPathComponent("assets", isDirectory: true)
        guard
            let enumerator = fileManager.enumerator(
                at: assets,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles])
        else { return }

        while let file = enumerator.nextObject() as? URL {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                !fileManager.isExecutableFile(atPath: file.path), isExecutablePayload(file)
            else { continue }
            let attributes = try fileManager.attributesOfItem(atPath: file.path)
            let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0o644
            let executeBits = (permissions & 0o444) >> 2
            try fileManager.setAttributes(
                [.posixPermissions: permissions | executeBits], ofItemAtPath: file.path)
        }
    }

    private nonisolated static func isExecutablePayload(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4) else { return false }
        let bytes = Array(data)
        if bytes.starts(with: [0x23, 0x21]) { return true }
        return [
            [0xCA, 0xFE, 0xBA, 0xBE], [0xBE, 0xBA, 0xFE, 0xCA],
            [0xCA, 0xFE, 0xBA, 0xBF], [0xBF, 0xBA, 0xFE, 0xCA],
            [0xCE, 0xFA, 0xED, 0xFE], [0xCF, 0xFA, 0xED, 0xFE],
            [0xFE, 0xED, 0xFA, 0xCE], [0xFE, 0xED, 0xFA, 0xCF]
        ].contains(bytes)
    }

    // MARK: - Install

    enum InstallError: LocalizedError {
        case notAnExtension(URL)
        case noBuiltCommands(String)
        case wrongPlatform(String)
        case copyFailed(String)
        case unsafeLink(String)
        case outsideLibrary(String)
        case nameClash(String, installed: String)

        var errorDescription: String? {
            switch self {
            case .notAnExtension(let url):
                return String(
                    localized: """
                        \(url.lastPathComponent) doesn't contain a Raycast extension (no package.json \
                        with commands).
                        """)
            case .noBuiltCommands(let name):
                return String(
                    localized: """
                        \(name) has no built command bundles. Tinycast installs prebuilt extensions — run \
                        `ray build` in the extension folder first, or import one from an installed Raycast.
                        """)
            case .wrongPlatform(let name):
                return String(localized: "\(name) doesn't support macOS.")
            case .copyFailed(let reason):
                return String(localized: "Couldn't install the extension: \(reason)")
            case .unsafeLink(let path):
                return String(localized: "“\(path)” links outside the extension, so it can't be installed.")
            case .outsideLibrary(let name):
                return String(localized: "“\(name)” isn't inside Tinycast's extensions folder.")
            case .nameClash(let name, let installed):
                return String(
                    localized: """
                        “\(name)” would share its files and settings with the installed “\(installed)”, \
                        so it wasn't installed. Uninstall that one first.
                        """)
            }
        }
    }

    /// Manifest, built commands, `assets/` and any bundled `node_modules` — never `.js.map`s.
    @discardableResult
    static func install(
        from source: URL, in directory: URL = ExtensionCatalog.extensionsDirectory()
    ) throws -> InstalledExtension {
        let manifest: ExtensionManifest
        do {
            manifest = try ExtensionManifest.load(directory: source)
        } catch let error as ExtensionManifest.ParseError {
            guard case .unsafeName = error else { throw InstallError.notAnExtension(source) }
            throw error
        }
        guard manifest.supportsMacOS else { throw InstallError.wrongPlatform(manifest.title) }

        let fm = FileManager.default
        let built = manifest.commands.filter {
            fm.fileExists(atPath: source.appendingPathComponent("\($0.name).js").path)
        }
        guard !built.isEmpty else { throw InstallError.noBuiltCommands(manifest.title) }

        let files = ["package.json"] + built.map { "\($0.name).js" }
        for file in files where isSymbolicLink(source.appendingPathComponent(file)) {
            throw InstallError.unsafeLink(file)
        }
        for item in files + ["assets", "node_modules"] {
            try rejectEscapingLinks(in: source.appendingPathComponent(item), within: source)
        }

        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(
            manifest.name.replacingOccurrences(of: "/", with: "-"), isDirectory: true)
        guard isEntry(destination, of: directory) else {
            throw InstallError.outsideLibrary(manifest.name)
        }
        if let installed = clashingInstall(of: manifest.name, at: destination, in: directory) {
            throw InstallError.nameClash(manifest.title, installed: installed)
        }
        do {
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            for file in files {
                try fm.copyItem(
                    at: source.appendingPathComponent(file),
                    to: destination.appendingPathComponent(file))
            }
            let assets = source.appendingPathComponent("assets")
            if fm.fileExists(atPath: assets.path) {
                try fm.copyItem(at: assets, to: destination.appendingPathComponent("assets"))
            }
            let nodeModules = source.appendingPathComponent("node_modules")
            if fm.fileExists(atPath: nodeModules.path) {
                try fm.copyItem(
                    at: nodeModules, to: destination.appendingPathComponent("node_modules"))
            }
            try restoreExecutablePermissions(in: destination)
        } catch {
            throw InstallError.copyFailed(error.localizedDescription)
        }

        // Re-read from the install location so the returned value points at the copy.
        let installedManifest = try ExtensionManifest.load(directory: destination)
        return InstalledExtension(manifest: installedManifest, directory: destination)
    }

    /// `safeName` keys support, storage and the Keychain item, and APFS folds case: one owner each.
    private static func clashingInstall(
        of name: String, at destination: URL, in directory: URL
    ) -> String? {
        let folder = destination.lastPathComponent
        let entries =
            (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        for entry in entries {
            let existing = try? ExtensionManifest.load(directory: entry)
            // The same extension again, or a broken copy in its own folder, is a reinstall.
            guard existing?.name != name, existing != nil || entry.lastPathComponent != folder
            else { continue }
            let sharesFolder = entry.lastPathComponent.lowercased() == folder.lowercased()
            let sharesKey = existing.map { safeName($0.name).lowercased() == safeName(name).lowercased() }
            if sharesFolder || sharesKey == true {
                return existing?.title ?? entry.lastPathComponent
            }
        }
        return nil
    }

    /// Both paths it owns: nothing else collects the scratch dir, and the dialog promises it goes.
    static func uninstall(
        _ installed: InstalledExtension,
        extensionsDirectory: URL = ExtensionCatalog.extensionsDirectory(),
        supportRoot: URL = ExtensionCatalog.supportRoot()
    ) throws {
        let name = installed.manifest.name
        let support = supportPath(for: name, in: supportRoot)
        guard ExtensionPathName.isValidExtensionName(name),
            isEntry(installed.directory, of: extensionsDirectory), isEntry(support, of: supportRoot)
        else { throw InstallError.outsideLibrary(name) }
        try? FileManager.default.removeItem(at: support)
        try FileManager.default.removeItem(at: installed.directory)
    }

    // MARK: - Path safety

    /// One named entry directly inside `root`, so a remove or a copy can never land above it.
    nonisolated static func isEntry(_ url: URL, of root: URL) -> Bool {
        let name = url.lastPathComponent
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return false }
        return canonicalComponents(of: url.deletingLastPathComponent()) == canonicalComponents(of: root)
    }

    /// Strictly below `root` once `..` and links resolve, so a manifest path can't reach past it.
    nonisolated static func isInside(_ url: URL, of root: URL) -> Bool {
        let base = canonicalComponents(of: root)
        let resolved = canonicalComponents(of: url)
        return resolved.count > base.count && resolved.starts(with: base)
    }

    /// A relative link that stays inside survives a copy, as `node_modules/.bin` needs; nothing else.
    nonisolated static func rejectEscapingLinks(in item: URL, within root: URL) throws {
        let base = canonicalComponents(of: root)
        try rejectIfEscaping(item, base: base)
        guard
            let walker = FileManager.default.enumerator(
                at: item, includingPropertiesForKeys: nil, options: [])
        else { return }
        while let entry = walker.nextObject() as? URL {
            try rejectIfEscaping(entry, base: base)
        }
    }

    private nonisolated static func rejectIfEscaping(_ item: URL, base: [String]) throws {
        guard isSymbolicLink(item) else { return }
        let parent = canonicalComponents(of: item.deletingLastPathComponent())
        let relative = Array(parent.dropFirst(base.count)) + [item.lastPathComponent]
        let shown = relative.joined(separator: "/")
        let target = try FileManager.default.destinationOfSymbolicLink(atPath: item.path)
        guard !target.hasPrefix("/"), parent.starts(with: base) else {
            throw InstallError.unsafeLink(shown)
        }
        var folded = relative.dropLast()
        var descended = false
        for component in target.split(separator: "/") where component != "." {
            guard component == ".." else {
                folded.append(String(component))
                descended = true
                continue
            }
            // `link/..` climbs from wherever that link lands, which no lexical fold can follow.
            guard !descended, !folded.isEmpty else { throw InstallError.unsafeLink(shown) }
            folded.removeLast()
        }
        // A live target must resolve inside too; a dangling one can't, so the fold alone decides.
        let isLive = FileManager.default.fileExists(atPath: item.path)
        guard !isLive || canonicalComponents(of: item).starts(with: base) else {
            throw InstallError.unsafeLink(shown)
        }
    }

    /// `lstat`, never `stat`, so a link to something missing still counts as a link.
    private nonisolated static func isSymbolicLink(_ url: URL) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return attributes?[.type] as? FileAttributeType == .typeSymbolicLink
    }

    /// Resolved on both sides, so `/var` and `/private/var` compare equal.
    private nonisolated static func canonicalComponents(of url: URL) -> [String] {
        url.standardizedFileURL.resolvingSymlinksInPath().pathComponents
    }

    /// Raycast keys installs by UUID, so only the manifest says what a directory holds.
    nonisolated static func importableFromRaycast() -> [InstalledExtension] {
        let fm = FileManager.default
        let entries = raycastExtensionRoots().flatMap { root in
            (try? fm.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        }
        return
            entries
            .compactMap { directory -> InstalledExtension? in
                guard let manifest = try? ExtensionManifest.load(directory: directory),
                    manifest.supportsMacOS,
                    // Skip half-installed or source-only directories.
                    manifest.commands.contains(where: {
                        fm.fileExists(atPath: directory.appendingPathComponent("\($0.name).js").path)
                    })
                else { return nil }
                return InstalledExtension(manifest: manifest, directory: directory)
            }
            // Both channels can hold one extension; the earlier root wins, so it is offered once.
            .reduce(into: [InstalledExtension]()) { unique, candidate in
                guard !unique.contains(where: { $0.manifest.name == candidate.manifest.name }) else {
                    return
                }
                unique.append(candidate)
            }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }
}
