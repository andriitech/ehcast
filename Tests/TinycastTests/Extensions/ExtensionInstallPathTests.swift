import Foundation
import Testing

@testable import Tinycast

/// Crafted packages under a scratch tree: `outside/` holds sentinels, `extensions/` is the library.
struct ExtensionInstallPathTests {
    private let scratch: ScratchDirectory
    private var root: URL { scratch.url }
    private var library: URL { root.appending(path: "extensions", directoryHint: .isDirectory) }
    private var supportRoot: URL { root.appending(path: "extension-support", directoryHint: .isDirectory) }
    private var source: URL { root.appending(path: "source", directoryHint: .isDirectory) }
    private var outside: URL { root.appending(path: "outside", directoryHint: .isDirectory) }

    init() throws {
        scratch = try ScratchDirectory("extension-install")
        let fm = FileManager.default
        for folder in [library, supportRoot, source, outside] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("keep".utf8).write(to: outside.appending(path: "sentinel.txt"))
        try fm.createDirectory(
            at: library.appending(path: "keep", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: root.appending(path: "x.js"))
    }

    @Test(arguments: ["github", "color-picker", "@raycast/foo-bar", "a.b_c-1", "Coffee2"])
    func plainNamesAreValid(_ name: String) {
        #expect(ExtensionPathName.isValidExtensionName(name))
    }

    @Test(arguments: ["", ".", "..", "a/../b", ".hidden", "-dash", "/abs", "@scope/..", "@../x", "a b", "a\\b"])
    func pathLikeExtensionNamesAreInvalid(_ name: String) {
        #expect(!ExtensionPathName.isValidExtensionName(name))
    }

    @Test(arguments: ["../x", "x/y", "..", ".", ".x", "@scope/x", ""])
    func pathLikeCommandNamesAreInvalid(_ name: String) {
        #expect(!ExtensionPathName.isValidCommandName(name))
    }

    @Test func loadingRefusesAPathLikeName() throws {
        try writePackage(name: "..")
        #expect(throws: ExtensionManifest.ParseError.self) {
            try ExtensionManifest.load(directory: source)
        }
    }

    @Test(arguments: ["..", ".", "a/../b", ".hidden", "@scope/../.."])
    func installRefusesAPathLikeExtensionName(_ name: String) throws {
        try writePackage(name: name)
        let before = try snapshot()
        #expect(throws: ExtensionManifest.ParseError.self) {
            try ExtensionCatalog.install(from: source, in: library)
        }
        #expect(try snapshot() == before)
    }

    @Test func installRefusesACommandThatClimbsOut() throws {
        try writePackage(name: "climber", commands: ["../x"])
        let before = try snapshot()
        #expect(throws: ExtensionManifest.ParseError.self) {
            try ExtensionCatalog.install(from: source, in: library)
        }
        #expect(try snapshot() == before)
    }

    @Test(arguments: LinkCase.allCases)
    func installRefusesALinkOutOfThePackage(_ link: LinkCase) throws {
        try writePackage(name: "linker")
        try link.plant(in: source, outside: outside)
        let before = try snapshot()
        #expect(throws: ExtensionCatalog.InstallError.self) {
            try ExtensionCatalog.install(from: source, in: library)
        }
        #expect(try snapshot() == before)
    }

    @Test func installRefusesALinkedManifest() throws {
        try writePackage(name: "linked-manifest")
        let manifest = source.appending(path: "package.json")
        let real = outside.appending(path: "package.json")
        try FileManager.default.moveItem(at: manifest, to: real)
        try FileManager.default.createSymbolicLink(at: manifest, withDestinationURL: real)
        #expect(throws: ExtensionCatalog.InstallError.self) {
            try ExtensionCatalog.install(from: source, in: library)
        }
        #expect(!FileManager.default.fileExists(atPath: library.appending(path: "linked-manifest").path))
    }

    @Test func aWellFormedPackageInstallsWithItsInsideLinks() throws {
        try writePackage(name: "@raycast/good", commands: ["index", "menu-bar"])
        let assets = source.appending(path: "assets", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        try Data("png".utf8).write(to: assets.appending(path: "icon.png"))
        try FileManager.default.createSymbolicLink(
            atPath: assets.appending(path: "alias.png").path, withDestinationPath: "icon.png")
        let bin = source.appending(path: "node_modules/.bin", directoryHint: .isDirectory)
        let package = source.appending(path: "node_modules/tool", directoryHint: .isDirectory)
        for folder in [bin, package] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("module.exports = 1".utf8).write(to: package.appending(path: "cli.js"))
        try FileManager.default.createSymbolicLink(
            atPath: bin.appending(path: "tool").path, withDestinationPath: "../tool/cli.js")

        let installed = try ExtensionCatalog.install(from: source, in: library)

        #expect(installed.directory.lastPathComponent == "@raycast-good")
        #expect(ExtensionCatalog.isEntry(installed.directory, of: library))
        #expect(installed.manifest.commands.allSatisfy { installed.bundleURL(for: $0) != nil })
        let alias = installed.directory.appending(path: "assets/alias.png")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: alias.path) == "icon.png")
        #expect(FileManager.default.fileExists(atPath: installed.directory.appending(path: "node_modules/.bin/tool").path))
    }

    @Test func reinstallingReplacesOnlyItsOwnDirectory() throws {
        try writePackage(name: "again")
        try ExtensionCatalog.install(from: source, in: library)
        let installed = try ExtensionCatalog.install(from: source, in: library)
        #expect(installed.directory.lastPathComponent == "again")
        #expect(FileManager.default.fileExists(atPath: library.appending(path: "keep").path))
    }

    @Test(arguments: [("@clash/name", "clash-name"), ("clash-name", "@clash/name"), ("Foo", "foo"),
        ("@Scope/Tool", "scope-tool")])
    func aNameThatSharesAnInstalledOnesKeysIsAClash(_ first: String, _ second: String) throws {
        try writePackage(name: first)
        let installed = try ExtensionCatalog.install(from: source, in: library)
        try writePackage(name: second)
        let error = #expect(throws: ExtensionCatalog.InstallError.self) {
            try ExtensionCatalog.install(from: source, in: library)
        }
        guard case .nameClash = error else {
            Issue.record("expected a name clash, got \(String(describing: error))")
            return
        }
        let kept = try ExtensionManifest.load(directory: installed.directory)
        #expect(kept.name == first)
    }

    @Test func aBrokenCopyInItsOwnFolderIsReplaced() throws {
        let broken = library.appending(path: "mended", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try writePackage(name: "mended")
        let installed = try ExtensionCatalog.install(from: source, in: library)
        #expect(installed.manifest.name == "mended")
    }

    @Test func uninstallRemovesTheDirectoryAndItsSupportFolder() throws {
        try writePackage(name: "@scope/leaving")
        let installed = try ExtensionCatalog.install(from: source, in: library)
        let support = ExtensionCatalog.supportPath(for: installed.manifest.name, in: supportRoot)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)

        try ExtensionCatalog.uninstall(installed, extensionsDirectory: library, supportRoot: supportRoot)

        #expect(!FileManager.default.fileExists(atPath: installed.directory.path))
        #expect(!FileManager.default.fileExists(atPath: support.path))
        #expect(FileManager.default.fileExists(atPath: library.appending(path: "keep").path))
    }

    @Test(arguments: ["..", ".", "a/../b"])
    func uninstallRefusesAPathLikeName(_ name: String) throws {
        let manifest = try #require(ExtensionManifest(json: Self.packageJSON(name: name, commands: ["index"])))
        let installed = InstalledExtension(
            manifest: manifest, directory: library.appending(path: "keep", directoryHint: .isDirectory))
        let before = try snapshot()
        #expect(throws: ExtensionCatalog.InstallError.self) {
            try ExtensionCatalog.uninstall(installed, extensionsDirectory: library, supportRoot: supportRoot)
        }
        #expect(try snapshot() == before)
    }

    @Test func uninstallRefusesADirectoryOutsideTheLibrary() throws {
        let manifest = try #require(ExtensionManifest(json: Self.packageJSON(name: "stray", commands: ["index"])))
        let before = try snapshot()
        for directory in [outside, library, library.appending(path: "keep/..", directoryHint: .isDirectory)] {
            let installed = InstalledExtension(manifest: manifest, directory: directory)
            #expect(throws: ExtensionCatalog.InstallError.self) {
                try ExtensionCatalog.uninstall(installed, extensionsDirectory: library, supportRoot: supportRoot)
            }
        }
        #expect(try snapshot() == before)
    }

    @Test(arguments: LinkCase.allCases)
    func anExtractedArchiveWithALinkOutIsRefused(_ link: LinkCase) throws {
        try writePackage(name: "archived")
        try link.plant(in: source, outside: outside)
        #expect(throws: ExtensionCatalog.InstallError.self) {
            try ExtensionCatalog.rejectEscapingLinks(in: source, within: source)
        }
    }

    @Test func anExtractedArchiveWithOnlyInsideLinksIsAccepted() throws {
        try writePackage(name: "archived")
        let assets = source.appending(path: "assets", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: assets.appending(path: "up").path, withDestinationPath: "../package.json")
        try ExtensionCatalog.rejectEscapingLinks(in: source, within: source)
    }

    @Test func aDanglingLinkThatStaysInsideIsAccepted() throws {
        try writePackage(name: "archived")
        let bin = source.appending(path: "node_modules/.bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: bin.appending(path: "gone").path, withDestinationPath: "../gone/cli.js")
        try ExtensionCatalog.rejectEscapingLinks(in: source, within: source)
    }

    @Test(arguments: [
        "../../outside/sentinel.txt", "../../../outside/sentinel.txt", "link/sentinel.txt",
        "assets/link/sentinel.txt", "a/b/root/../../outside/sentinel.txt"
    ])
    func anIconThatResolvesOutsideTheExtensionIsNone(_ icon: String) throws {
        let installed = try iconFixture(icon: icon)
        #expect(installed.iconPath == nil)
        let command = try #require(installed.manifest.commands.first)
        #expect(installed.commandIconPath(command) == nil)
    }

    @Test func anIconInsideTheExtensionResolves() throws {
        let installed = try iconFixture(icon: "icon.png")
        let assets = installed.directory.appending(path: "assets")
        #expect(installed.iconPath == assets.appending(path: "icon.png").path)
        let command = try #require(installed.manifest.commands.first)
        #expect(installed.commandIconPath(command) == assets.appending(path: "icon.png").path)
        let atRoot = try iconFixture(icon: "logo.png")
        #expect(atRoot.iconPath == atRoot.directory.appending(path: "logo.png").path)
    }

    // MARK: - Fixtures

    /// An installed `iconic` whose extension and command name `icon`, with links out and to itself.
    private func iconFixture(icon: String) throws -> InstalledExtension {
        let fm = FileManager.default
        let directory = library.appending(path: "iconic", directoryHint: .isDirectory)
        let assets = directory.appending(path: "assets", directoryHint: .isDirectory)
        if !fm.fileExists(atPath: assets.path) {
            try fm.createDirectory(at: assets, withIntermediateDirectories: true)
            try Data("png".utf8).write(to: assets.appending(path: "icon.png"))
            try Data("png".utf8).write(to: directory.appending(path: "logo.png"))
            try fm.createSymbolicLink(at: assets.appending(path: "link"), withDestinationURL: outside)
            let deep = assets.appending(path: "a/b", directoryHint: .isDirectory)
            try fm.createDirectory(at: deep, withIntermediateDirectories: true)
            try fm.createSymbolicLink(atPath: deep.appending(path: "root").path, withDestinationPath: "../../..")
        }
        let json: [String: Any] = [
            "name": "iconic", "title": "Iconic", "icon": icon,
            "commands": [["name": "index", "title": "Index", "icon": icon]]
        ]
        let manifest = try #require(ExtensionManifest(json: json))
        return InstalledExtension(manifest: manifest, directory: directory)
    }

    enum LinkCase: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case absolute, relativeEscape, deepRelativeEscape, assetsFolder, climbThroughLink, commandFolder

        var testDescription: String { rawValue }

        func plant(in source: URL, outside: URL) throws {
            let fm = FileManager.default
            let assets = source.appending(path: "assets", directoryHint: .isDirectory)
            let nested = assets.appending(path: "a/b", directoryHint: .isDirectory)
            switch self {
            case .absolute:
                try fm.createDirectory(at: assets, withIntermediateDirectories: true)
                try fm.createSymbolicLink(
                    atPath: assets.appending(path: "secret").path,
                    withDestinationPath: outside.appending(path: "sentinel.txt").path)
            case .relativeEscape:
                try fm.createDirectory(at: assets, withIntermediateDirectories: true)
                try fm.createSymbolicLink(
                    atPath: assets.appending(path: "secret").path,
                    withDestinationPath: "../../outside/sentinel.txt")
            case .deepRelativeEscape:
                try fm.createDirectory(at: nested, withIntermediateDirectories: true)
                try fm.createSymbolicLink(
                    atPath: nested.appending(path: "secret").path,
                    withDestinationPath: "../../../../outside")
            case .assetsFolder:
                try fm.createSymbolicLink(atPath: assets.path, withDestinationPath: "../outside")
            case .climbThroughLink:
                try fm.createDirectory(at: assets, withIntermediateDirectories: true)
                try fm.createSymbolicLink(atPath: assets.appending(path: "up").path, withDestinationPath: "..")
                try fm.createSymbolicLink(
                    atPath: assets.appending(path: "secret").path, withDestinationPath: "up/../../missing/key")
            case .commandFolder:
                let command = source.appending(path: "index.js", directoryHint: .isDirectory)
                try fm.removeItem(at: command)
                try fm.createDirectory(at: command, withIntermediateDirectories: true)
                try fm.createSymbolicLink(
                    atPath: command.appending(path: "secret").path,
                    withDestinationPath: outside.appending(path: "sentinel.txt").path)
            }
        }
    }

    private static func packageJSON(name: String, commands: [String]) -> [String: Any] {
        ["name": name, "title": "Fixture", "commands": commands.map { ["name": $0, "title": $0] }]
    }

    private func writePackage(name: String, commands: [String] = ["index"]) throws {
        let data = try JSONSerialization.data(withJSONObject: Self.packageJSON(name: name, commands: commands))
        try data.write(to: source.appending(path: "package.json"))
        for command in commands where !command.contains("/") {
            try Data("module.exports = {}".utf8).write(to: source.appending(path: "\(command).js"))
        }
    }

    /// Every path under the scratch tree but the package being installed, as a change detector.
    private func snapshot() throws -> Set<String> {
        let walker = try #require(FileManager.default.enumerator(atPath: root.path))
        return Set(walker.compactMap { $0 as? String }.filter { !$0.hasPrefix("source") })
    }
}
