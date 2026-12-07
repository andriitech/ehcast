import AppKit

/// Offers snippets at the caret while a keyword is half typed, taking keys only while it shows.
@MainActor
final class SnippetSuggestionManager {
    @MainActor
    protocol KeyTap: AnyObject {
        var onCommand: ((SnippetSuggestionKeys.Command) -> Void)? { get set }
        var isStarted: Bool { get }
        func start() -> Bool
        func stop()
        func arm(generation: UInt64) -> Bool
        func disarm()
    }

    @MainActor
    protocol Presenter: AnyObject {
        func show(
            rows: [SnippetSuggestionList.Row], highlight: Int, caret: CGRect, metrics: InterfaceMetrics,
            onPick: @escaping (Int) -> Void)
        func hide()
        func release()
        func contains(_ screenPoint: CGPoint) -> Bool
    }

    typealias Accept = @MainActor (StoredSnippet.ID, _ fragment: String, InjectionTarget) -> Void

    /// Where the list sits, and whether the field it was found in still ends in a fragment.
    struct Caret {
        let rect: CGRect
        let endsWith: @MainActor (_ fragment: String) async -> Bool
    }

    private struct Anchor {
        let triggerOffset: Int
        let caret: Caret
        let target: InjectionTarget
    }

    private var isRunning = false

    private let listener: SnippetKeywordListener
    private let keyTap: any KeyTap
    private let presenter: any Presenter
    private let locateCaret: @MainActor (InjectionTarget) async -> Caret?
    private let currentTarget: @MainActor () -> InjectionTarget?
    /// Delivery's own gate, so no list takes a key for a target an accept could not reach.
    private let canDeliver: @MainActor (InjectionTarget) -> Bool
    private let metrics: @MainActor () -> InterfaceMetrics
    /// Where a pressed mouse button is, nil while none is down.
    private let pressedMouseLocation: @MainActor () -> CGPoint?
    private let now: () -> Date
    private let sleep: @MainActor (Duration) async -> Void
    private let accept: Accept

    /// All that is kept while stopped: the table is built only once suggestions start.
    private var records: [StoredSnippet] = []
    private var policy = SnippetSuggestionPolicy()
    private var anchor: Anchor?
    /// Rows the tap may act on; a highlight move keeps it, so a fast second ↓ is never stale.
    private var armedGeneration: UInt64?
    private var lookup: Task<Void, Never>?
    private var lookupOffset: Int?
    /// A trigger that could not show a list is not tried again on every keystroke.
    private var abandonedOffset: Int?
    private var lastBufferChange: Date?
    /// The listener's idle reset waits for the next key, so a list left alone needs its own.
    private var idleHide: Task<Void, Never>?
    private var acceptance: Task<Void, Never>?

    init(
        listener: SnippetKeywordListener,
        keyTap: any KeyTap,
        presenter: any Presenter,
        locateCaret: @escaping @MainActor (InjectionTarget) async -> Caret? =
            SnippetSuggestionManager.caret(of:),
        currentTarget: @escaping @MainActor () -> InjectionTarget? = InjectionTarget.current,
        canDeliver: @escaping @MainActor (InjectionTarget) -> Bool,
        metrics: @escaping @MainActor () -> InterfaceMetrics,
        pressedMouseLocation: @escaping @MainActor () -> CGPoint? = {
            NSEvent.pressedMouseButtons == 0 ? nil : NSEvent.mouseLocation
        },
        now: @escaping () -> Date = Date.init,
        sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        accept: @escaping Accept
    ) {
        self.listener = listener
        self.keyTap = keyTap
        self.presenter = presenter
        self.locateCaret = locateCaret
        self.currentTarget = currentTarget
        self.canDeliver = canDeliver
        self.metrics = metrics
        self.pressedMouseLocation = pressedMouseLocation
        self.now = now
        self.sleep = sleep
        self.accept = accept
    }

    static func caret(of target: InjectionTarget) async -> Caret? {
        switch target {
        case .external(let app):
            let pid = app.processIdentifier
            guard let location = await CaretLocator.caretLocation(pid: pid) else { return nil }
            return Caret(rect: location.rect) { fragment in
                await CaretLocator.field(location.field, isFocusedIn: pid, endingWith: fragment)
            }
        case .ownEditor(let editor):
            // In-process delivery reads the editor's own storage before it replaces anything.
            return CaretLocator.caretRect(in: editor).map { Caret(rect: $0) { _ in true } }
        }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        buildTable()
        keyTap.onCommand = { [weak self] in self?.handle($0) }
        listener.onBufferChange = { [weak self] in self?.bufferDidChange($0) }
    }

    /// The tap is created on the first list, so it is only torn down here.
    func stop() {
        guard isRunning else { return }
        isRunning = false
        listener.onBufferChange = nil
        keyTap.onCommand = nil
        hide()
        cancelLookup()
        cancelAcceptance()
        keyTap.stop()
        presenter.release()
        policy = SnippetSuggestionPolicy()
        lastBufferChange = nil
    }

    func update(_ records: [StoredSnippet]) {
        self.records = records
        guard isRunning else { return }
        buildTable()
        render()
    }

    func bufferDidChange(_ buffer: String) {
        guard isRunning else { return }
        // A key typed while an accept checks its field moves the caret that check read.
        cancelAcceptance()
        let changedAt = now()
        // The listener's idle reset lands inside the next keystroke, so it is replayed on its own.
        if let lastBufferChange,
            changedAt.timeIntervalSince(lastBufferChange) > SnippetKeywordPolicy.timeout
        {
            policy.update(buffer: "")
        }
        lastBufferChange = changedAt
        // A click on a row resets the listener before the row's button sees its mouse-up.
        if buffer.isEmpty, let click = pressedMouseLocation(), presenter.contains(click) { return }
        policy.update(buffer: buffer)
        render()
    }

    private func buildTable() {
        policy.update(candidates: records.compactMap(SnippetSuggestionPolicy.Candidate.init(record:)))
    }

    private func render() {
        guard let suggestions = policy.suggestions else {
            hide()
            cancelLookup()
            abandonedOffset = nil
            return
        }
        if let anchor, anchor.triggerOffset == suggestions.triggerOffset {
            present(suggestions, at: anchor, arming: true)
            return
        }
        hide()
        locateCaret(for: suggestions.triggerOffset)
    }

    private func locateCaret(for triggerOffset: Int) {
        guard lookupOffset != triggerOffset, abandonedOffset != triggerOffset else { return }
        cancelLookup()
        guard let target = currentTarget(), canDeliver(target), keyTap.isStarted || keyTap.start()
        else { return }
        lookupOffset = triggerOffset
        lookup = Task { [weak self, locateCaret] in
            let caret = await locateCaret(target)
            guard let self, !Task.isCancelled, self.isRunning, self.lookupOffset == triggerOffset else {
                return
            }
            self.lookupOffset = nil
            self.lookup = nil
            guard let suggestions = self.policy.suggestions, suggestions.triggerOffset == triggerOffset
            else { return }
            guard let caret else {
                self.abandonedOffset = triggerOffset
                return
            }
            let anchor = Anchor(triggerOffset: triggerOffset, caret: caret, target: target)
            self.anchor = anchor
            self.present(suggestions, at: anchor, arming: true)
        }
    }

    private func present(
        _ suggestions: SnippetSuggestionPolicy.Suggestions, at anchor: Anchor, arming: Bool
    ) {
        if arming {
            // Armed before it shows: a list whose keys the tap cannot take is never on screen.
            guard keyTap.arm(generation: suggestions.generation) else {
                hide()
                abandonedOffset = suggestions.triggerOffset
                return
            }
            armedGeneration = suggestions.generation
        }
        guard let generation = armedGeneration else { return }
        presenter.show(
            rows: suggestions.rows.map {
                SnippetSuggestionList.Row(preview: $0.preview, name: $0.name, keyword: $0.keyword)
            },
            highlight: suggestions.highlight, caret: anchor.caret.rect, metrics: metrics(),
            onPick: { [weak self] index in self?.pick(index, generation: generation) })
        scheduleIdleHide()
    }

    private func scheduleIdleHide() {
        idleHide?.cancel()
        idleHide = Task { [weak self, sleep] in
            await sleep(.seconds(SnippetKeywordPolicy.timeout))
            guard !Task.isCancelled, let self else { return }
            self.policy.update(buffer: "")
            self.hide()
        }
    }

    /// Disarms first, so no key is taken for a list already on its way out.
    private func hide() {
        idleHide?.cancel()
        idleHide = nil
        keyTap.disarm()
        armedGeneration = nil
        anchor = nil
        presenter.hide()
    }

    private func cancelLookup() {
        lookup?.cancel()
        lookup = nil
        lookupOffset = nil
    }

    private func cancelAcceptance() {
        acceptance?.cancel()
        acceptance = nil
    }

    private func handle(_ command: SnippetSuggestionKeys.Command) {
        guard command.generation == armedGeneration, let suggestions = policy.suggestions, let anchor
        else { return }
        switch command.intent {
        case .moveUp:
            moveHighlight(.up, at: anchor)
        case .moveDown:
            moveHighlight(.down, at: anchor)
        case .accept:
            acceptRow(suggestions.highlighted, of: suggestions, at: anchor)
        case .dismiss:
            policy.dismiss(at: suggestions.triggerOffset)
            hide()
        }
    }

    private func moveHighlight(_ direction: SnippetSuggestionPolicy.Direction, at anchor: Anchor) {
        guard let moved = policy.moveHighlight(direction) else { return }
        present(moved, at: anchor, arming: false)
    }

    private func pick(_ index: Int, generation: UInt64) {
        guard generation == armedGeneration, let suggestions = policy.suggestions, let anchor,
            suggestions.rows.indices.contains(index)
        else { return }
        acceptRow(suggestions.rows[index], of: suggestions, at: anchor)
    }

    private func acceptRow(
        _ row: SnippetSuggestionPolicy.Candidate, of suggestions: SnippetSuggestionPolicy.Suggestions,
        at anchor: Anchor
    ) {
        hide()
        policy.update(buffer: "")
        // The taken key never reached the listener, so its buffer still ends in the fragment.
        listener.clearBuffer()
        let (id, fragment, target) = (row.id, suggestions.fragment, anchor.target)
        acceptance = Task { [weak self, accept] in
            guard await anchor.caret.endsWith(fragment), !Task.isCancelled, let self, self.isRunning
            else { return }
            self.acceptance = nil
            accept(id, fragment, target)
        }
    }
}

extension SnippetSuggestionKeyTap: SnippetSuggestionManager.KeyTap {}

extension SnippetSuggestionPresenter: SnippetSuggestionManager.Presenter {}
