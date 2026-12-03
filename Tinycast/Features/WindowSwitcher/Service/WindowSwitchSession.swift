import AppKit

@MainActor
@Observable
final class WindowSwitchSession {
    typealias SweepOperation =
        @Sendable ([NSRunningApplication], [pid_t: Int]) async -> sending WindowSwitchSweep.Snapshot

    private(set) var snapshot: [WindowSwitchEntry] = []
    /// The rows the list reads: ranked once per query change, so one keystroke ranks once.
    private(set) var filtered: [WindowSwitchEntry] = []
    /// From `startSweep` until its rows land, so the list never claims there are no windows early.
    private(set) var isReading = false

    private var query = ""
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var sweepTask: Task<Void, Never>?
    @ObservationIgnored private let sweepOperation: SweepOperation
    /// Live AX handles, so they are never observed and never outlive the show.
    @ObservationIgnored private var elements: [Int: WindowSwitchSweep.Element] = [:]
    /// Held only while rows are shown, so an app that quits takes its rows with it.
    @ObservationIgnored private var terminationToken: NotificationCenter.ObservationToken?

    init(sweepOperation: @escaping SweepOperation = WindowSwitchSweep.snapshot(of:ranks:)) {
        self.sweepOperation = sweepOperation
    }

    /// `landed` runs only for the sweep still current, after its rows are in place.
    func startSweep(
        of apps: [NSRunningApplication], ranks: [pid_t: Int], landed: @escaping () -> Void = {}
    ) {
        clearRows()
        isReading = true
        let revision = revision
        sweepTask = Task { [weak self, sweepOperation] in
            let snapshot = await sweepOperation(apps, ranks)
            guard let self, self.revision == revision else { return }
            self.sweepTask = nil
            self.apply(snapshot)
            landed()
        }
    }

    func element(for handle: Int) -> WindowSwitchSweep.Element? { elements[handle] }

    func reset() {
        clearRows()
        query = ""
    }

    func filter(_ query: String) {
        self.query = query
        applyQuery()
    }

    func markMinimized(_ handle: Int) {
        guard let index = snapshot.firstIndex(where: { $0.handle == handle }) else { return }
        var entries = snapshot
        entries[index].isMinimized = true
        snapshot = WindowSwitchOrder.sorted(entries)
        applyQuery()
    }

    /// Supersedes any sweep in flight, so a late one can never publish over what follows it.
    private func clearRows() {
        revision &+= 1
        sweepTask?.cancel()
        sweepTask = nil
        isReading = false
        if let terminationToken {
            NSWorkspace.shared.notificationCenter.removeObserver(terminationToken)
        }
        terminationToken = nil
        snapshot = []
        filtered = []
        elements = [:]
    }

    private func apply(_ snapshot: WindowSwitchSweep.Snapshot) {
        isReading = false
        // An app that quit mid-sweep exited before the observer below could see it go.
        let gone = Set(snapshot.elements.compactMap { $0.value.app.isTerminated ? $0.key : nil })
        self.snapshot = WindowSwitchOrder.sorted(
            snapshot.entries.filter { !gone.contains($0.handle) })
        elements = snapshot.elements.filter { !gone.contains($0.key) }
        observeTerminations()
        applyQuery()
    }

    private func observeTerminations() {
        guard terminationToken == nil else { return }
        terminationToken = NSWorkspace.shared.notificationCenter.addObserver(
            of: NSWorkspace.shared, for: NSWorkspace.DidTerminateApplicationMessage.self
        ) { [weak self] in self?.removeWindows(of: $0.application.processIdentifier) }
    }

    private func removeWindows(of pid: pid_t) {
        let gone = Set(elements.compactMap { $0.value.app.processIdentifier == pid ? $0.key : nil })
        guard !gone.isEmpty else { return }
        for handle in gone { elements[handle] = nil }
        snapshot.removeAll { gone.contains($0.handle) }
        applyQuery()
    }

    private func applyQuery() {
        filtered = WindowSwitchQuery.rank(
            snapshot, for: query.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
