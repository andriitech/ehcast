import AppKit

/// Owns the Apple Shortcuts flow: discovery into the launcher slice, and the one run funnel.
@MainActor
@Observable
final class AppleShortcutCoordinator {
    private nonisolated static let bundleID = "com.apple.shortcuts"
    /// Every row draws the Shortcuts app's icon, so one cached bitmap serves the whole list.
    static let applicationURL =
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        ?? URL(fileURLWithPath: "/System/Applications/Shortcuts.app")
    /// A launcher open re-reads at most this often: each read spawns the `shortcuts` tool.
    static let rereadInterval: Duration = .seconds(5 * 60)

    /// The discovered library as rows, rebuilt only when the list itself changes.
    private(set) var entries: [AppEntry] = []

    private let settings: AppSettings
    private let appIndex: AppIndex
    private let hotKeys: HotKeyManager
    private let favorites: FavoritesStore
    private let visibility: VisibilityStore
    private let ranking: LauncherRankingStore
    private let aliases: AliasStore
    private let paletteCoordinator: PaletteCoordinator
    private unowned let core: AppCore
    /// Nil until a read succeeds, so the first one after launch always sweeps.
    @ObservationIgnored private var shortcuts: [AppleShortcut]?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    /// When the last successful read started; nil makes the next open read.
    @ObservationIgnored private var lastRead: ContinuousClock.Instant?
    /// When the user last left Shortcuts.app, where the library is edited.
    @ObservationIgnored private var leftEditor: ContinuousClock.Instant?
    @ObservationIgnored private var editorObserver: NotificationToken?

    init(
        settings: AppSettings, appIndex: AppIndex, hotKeys: HotKeyManager,
        favorites: FavoritesStore, visibility: VisibilityStore, ranking: LauncherRankingStore,
        aliases: AliasStore, paletteCoordinator: PaletteCoordinator, core: AppCore
    ) {
        self.settings = settings
        self.appIndex = appIndex
        self.hotKeys = hotKeys
        self.favorites = favorites
        self.visibility = visibility
        self.ranking = ranking
        self.aliases = aliases
        self.paletteCoordinator = paletteCoordinator
        self.core = core
    }

    func name(of id: UUID) -> String? {
        shortcuts?.first { $0.id == id }?.name
    }

    // MARK: - Feature presence

    /// Off forgets the library but frees nothing: only a successful read may say what is gone.
    func applyPresence() {
        guard settings.appleShortcutsEnabled else {
            shortcuts = nil
            entries = []
            appIndex.setAppleShortcuts([])
            forgetReads()
            return
        }
        refresh(force: true)
    }

    /// Runs on every launcher open, but reads only when stale; overlapping requests just drop.
    func refresh(force: Bool = false) {
        guard settings.appleShortcutsEnabled else { return forgetReads() }
        observeEditor()
        let started = ContinuousClock.now
        guard refreshTask == nil, force || isStale(at: started) else { return }
        refreshTask = Task {
            let found = try? await AppleShortcutRunner.list()
            refreshTask = nil
            // A failed read keeps the last good library, and with it every alias and binding.
            guard let found, settings.appleShortcutsEnabled else { return }
            lastRead = started
            guard found != shortcuts else { return }
            shortcuts = found
            entries = found.map { AppEntry($0, applicationURL: Self.applicationURL) }
            appIndex.setAppleShortcuts(entries)
            removeReferences(toShortcutsMissingFrom: found)
        }
    }

    /// Each read spawns a process, so an open skips one unless the library may have changed since.
    static func needsRead(
        lastRead: ContinuousClock.Instant?, leftEditor: ContinuousClock.Instant?,
        editorIsFrontmost: Bool, now: ContinuousClock.Instant
    ) -> Bool {
        // The palette never activates, so it opens over Shortcuts.app while a shortcut is edited.
        guard let lastRead, !editorIsFrontmost else { return true }
        if let leftEditor, leftEditor >= lastRead { return true }
        return lastRead.duration(to: now) >= rereadInterval
    }

    private func isStale(at now: ContinuousClock.Instant) -> Bool {
        let frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        return Self.needsRead(
            lastRead: lastRead, leftEditor: leftEditor, editorIsFrontmost: frontmost == Self.bundleID,
            now: now)
    }

    private func forgetReads() {
        lastRead = nil
        leftEditor = nil
        editorObserver = nil
    }

    private func observeEditor() {
        guard editorObserver == nil else { return }
        let center = NSWorkspace.shared.notificationCenter
        let token = center.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == Self.bundleID else { return }
            MainActor.assumeIsolated { self?.leftEditor = .now }
        }
        editorObserver = NotificationToken(token, center: center)
    }

    /// Frees what a deleted shortcut held, including one deleted while Ehcast wasn't running.
    private func removeReferences(toShortcutsMissingFrom live: [AppleShortcut]) {
        let keys =
            Array(aliases.aliases.keys) + favorites.keys + visibility.hiddenItemKeys
            + ranking.visits.keys
        let bound = Set(hotKeys.boundAppleShortcutIDs)
        let stale = AppleShortcut.staleIDs(referencedBy: keys, bound: bound, live: live)
        guard !stale.isEmpty else { return }
        for id in stale.intersection(bound) {
            let action = HotKeyAction.appleShortcut(id: id)
            if hotKeys.recordingAction == action { hotKeys.recordingAction = nil }
            hotKeys.setBinding(nil, for: action)
        }
        let entryIDs = Set(stale.map(AppleShortcut.entryID(for:)))
        favorites.remove(keys: entryIDs)
        visibility.removeItemKeys(entryIDs)
        aliases.removeKeys(entryIDs)
        for entryID in entryIDs {
            ranking.reset(itemKey: entryID)
        }
    }

    // MARK: - Running

    /// The one funnel for a launcher row and a global shortcut, so the switch can't be bypassed.
    func run(id: UUID) {
        guard settings.appleShortcutsEnabled else { return }
        // Focus goes back first: a shortcut usually acts on whatever the user was in.
        if paletteCoordinator.isVisible { paletteCoordinator.hidePalette() }
        let name = name(of: id) ?? String(localized: "Shortcut")
        Task {
            do throws(AppleShortcutRunner.Failure) {
                try await AppleShortcutRunner.run(id: id)
            } catch {
                await core.showNotice(
                    title: String(localized: "Couldn’t Run \(name)"), message: error.localizedDescription,
                    symbol: AppleShortcut.sfSymbol, tone: .danger)
            }
        }
    }

    func openShortcutsApp() {
        AppLauncher.launch(Self.applicationURL)
    }
}
