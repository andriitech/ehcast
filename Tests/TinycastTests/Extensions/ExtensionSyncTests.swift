import Foundation
import Testing

@testable import Tinycast

@MainActor
struct ExtensionSyncTests {
    private let scratch: ScratchDirectory
    private let queue: SyncedExtensionQueue

    init() throws {
        scratch = try ScratchDirectory("extension-sync")
        queue = SyncedExtensionQueue(directory: scratch.url)
    }

    @Test func aSyncedStoreExtensionWaitsForApprovalAndInstallsNothing() async throws {
        let receiver = Host(storage: scratch.url.appending(path: "receiver"))
        let source = ExtensionSyncSource(manager: receiver, queue: queue)

        let retry = await source.apply(try await arrival())

        #expect(retry == ["linear"])
        #expect(queue.pending() == [PendingSyncedExtension(name: "linear", handle: "linear-org")])
        #expect(receiver.installed.isEmpty)
        #expect(receiver.storage.preference(extension: "linear", key: "team") == nil)
    }

    @Test func approvingInstallsTheLookedUpListingAndTheRetriedArrivalSettles() async throws {
        let receiver = Host(storage: scratch.url.appending(path: "receiver"))
        let source = ExtensionSyncSource(manager: receiver, queue: queue)
        let changes = try await arrival()
        _ = await source.apply(changes)
        let entry = try #require(queue.pending().first)

        var asked: [String] = []
        var installedListings: [ExtensionListing] = []
        try await queue.approve(
            entry,
            lookup: { handle, name in
                asked.append("\(handle)/\(name)")
                return Self.listing(named: name)
            },
            install: { listing in
                installedListings.append(listing)
                receiver.installed.append(try Self.linear(in: scratch.url))
            })

        #expect(asked == ["linear-org/linear"])
        #expect(installedListings.map(\.name) == ["linear"])
        #expect(await source.apply(changes).isEmpty)
        #expect(queue.queued().isEmpty)
        #expect(receiver.storage.preference(extension: "linear", key: "team") == .string("core"))
    }

    @Test func aListingUnderAnotherNameIsNeverInstalled() async throws {
        let entry = PendingSyncedExtension(name: "linear", handle: "linear-org")
        var installs = 0

        await #expect(throws: ExtensionStoreError.self) {
            try await queue.approve(
                entry, lookup: { _, _ in Self.listing(named: "not-linear") }, install: { _ in installs += 1 })
        }
        #expect(installs == 0)
    }

    @Test func aDismissedExtensionStopsAskingButKeepsItsArrival() async throws {
        let receiver = Host(storage: scratch.url.appending(path: "receiver"))
        let source = ExtensionSyncSource(manager: receiver, queue: queue)
        let changes = try await arrival()
        _ = await source.apply(changes)

        queue.dismiss("linear")
        let retry = await source.apply(changes)

        #expect(queue.pending().isEmpty)
        #expect(queue.queued().map(\.name) == ["linear"])
        #expect(retry == ["linear"])
        #expect(receiver.installed.isEmpty)
    }

    @Test func aRemoteRemovalDropsTheWaitingEntryAndUninstallsAnInstalledOne() async throws {
        let receiver = Host(storage: scratch.url.appending(path: "receiver"))
        let source = ExtensionSyncSource(manager: receiver, queue: queue)
        _ = await source.apply(try await arrival())
        receiver.installed = [try Self.linear(in: scratch.url, named: "github")]

        _ = await source.apply(SyncChanges(deletions: ["linear", "github"]))

        #expect(queue.queued().isEmpty)
        #expect(receiver.uninstalled == ["github"])
    }

    @Test func nothingQueuesWhileExtensionsIsOff() async throws {
        let receiver = Host(storage: scratch.url.appending(path: "receiver"))
        receiver.isEnabled = false
        let source = ExtensionSyncSource(manager: receiver, queue: queue)

        let retry = await source.apply(try await arrival())

        #expect(retry == ["linear"])
        #expect(queue.queued().isEmpty)
    }

    @Test func aLockedItemHoldsBackTheSnapshotAndDefersItsArrival() async throws {
        let items = LockableSecretItems()
        let receiver = Host(storage: scratch.url.appending(path: "receiver"), items: items)
        receiver.installed = [try Self.linear(in: scratch.url)]
        let source = ExtensionSyncSource(manager: receiver, queue: queue)
        let changes = try await arrival()
        items.isLocked = true

        #expect(await source.snapshot() == nil)
        #expect(await source.payload(for: "linear") == nil)
        #expect(await source.apply(changes) == ["linear"])

        items.isLocked = false
        #expect(await source.apply(changes).isEmpty)
        #expect(receiver.storage.preference(extension: "linear", key: "team") == .string("core"))
        #expect(await source.snapshot()?["linear"] != nil)
    }

    /// What another Mac uploads for its installed `linear`, with its text preference set.
    private func arrival() async throws -> SyncChanges {
        let sender = Host(storage: scratch.url.appending(path: "sender"))
        sender.installed = [try Self.linear(in: scratch.url)]
        sender.storage.setPreference(extension: "linear", key: "team", value: .string("core"))
        sender.storage.setPreference(extension: "linear", key: "token", value: .string("secret"))
        let source = ExtensionSyncSource(
            manager: sender, queue: SyncedExtensionQueue(directory: scratch.url.appending(path: "sender")))
        let payload = try #require(await source.payload(for: "linear"))
        #expect(!String(decoding: payload, as: UTF8.self).contains("secret"))
        return SyncChanges(upserts: ["linear": payload])
    }

    private static func linear(in directory: URL, named name: String = "linear") throws -> InstalledExtension {
        let manifest = try #require(
            ExtensionManifest(json: [
                "name": name, "title": "Linear", "author": "someone", "owner": "linear-org",
                "commands": [["name": "search", "title": "Search Issues"]],
                "preferences": [
                    ["name": "team", "type": "textfield", "title": "Team"],
                    ["name": "token", "type": "password", "title": "Token"]
                ]
            ]))
        return InstalledExtension(manifest: manifest, directory: directory.appending(path: name))
    }

    private static func listing(named name: String) -> ExtensionListing {
        ExtensionListing(
            id: name, name: name, title: "Linear", summary: "", author: "linear-org", lightIconURL: nil,
            darkIconURL: nil, commandCount: 1, downloadCount: nil,
            downloadURL: URL(filePath: "/\(name).zip"), commitSHA: nil)
    }
}

@MainActor
private final class Host: ExtensionSyncHost {
    var isEnabled = true
    var installed: [InstalledExtension] = []
    var storeInstalled: [InstalledExtension] { installed }
    let storage: ExtensionStorage
    private(set) var uninstalled: [String] = []
    private let secretStore: ExtensionSecretStore

    init(storage directory: URL, items: (any ExtensionSecretItems)? = nil) {
        secretStore = ExtensionSecretStore(
            keychain: items ?? KeychainSecretStore(scope: "ExtensionSyncTests-\(UUID().uuidString)"))
        storage = ExtensionStorage(directory: directory, secretStore: secretStore, readRetryInterval: .zero)
    }

    isolated deinit {
        for account in (try? secretStore.accounts()) ?? [] {
            try? secretStore.remove(account: account)
        }
    }

    func extensionNamed(_ name: String) -> InstalledExtension? {
        installed.first { $0.manifest.name == name }
    }

    func uninstall(_ installedExtension: InstalledExtension) async {
        uninstalled.append(installedExtension.manifest.name)
        installed.removeAll { $0 == installedExtension }
    }
}
