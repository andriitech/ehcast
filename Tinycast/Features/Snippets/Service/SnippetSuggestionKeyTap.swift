import CoreGraphics
import Foundation
import OSLog
import Synchronization

private func snippetSuggestionKeyTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    return Unmanaged<SnippetSuggestionKeyTap.Session>.fromOpaque(userInfo).takeUnretainedValue()
        .handle(type, event)
}

@MainActor
final class SnippetSuggestionKeyTap {
    private static let logger = Logger(subsystem: "com.tinycast", category: "Snippets")

    /// Runs on the main actor; a command whose generation no longer matches the rows is stale.
    var onCommand: ((SnippetSuggestionKeys.Command) -> Void)?

    private let syntheticEventTag: Int64
    private var session: Session?
    private var loggedTapFailure = false

    init(syntheticEventTag: Int64) {
        self.syntheticEventTag = syntheticEventTag
    }

    isolated deinit {
        session?.stop()
    }

    var isStarted: Bool { session != nil }

    /// Created here, so a refused Accessibility grant fails synchronously and no list is shown.
    @discardableResult
    func start() -> Bool {
        guard session == nil else { return true }
        session = Session(syntheticEventTag: syntheticEventTag) { [weak self] source, command in
            self?.deliver(command, from: source)
        }
        guard session != nil else {
            if !loggedTapFailure {
                Self.logger.error("Failed to create the snippet suggestion key tap")
                loggedTapFailure = true
            }
            return false
        }
        loggedTapFailure = false
        return true
    }

    func stop() {
        session?.stop()
        session = nil
    }

    /// False when the system will not enable the tap; the session is dropped for a fresh one.
    func arm(generation: UInt64) -> Bool {
        guard let session, session.arm(generation: generation) else {
            stop()
            return false
        }
        return true
    }

    func disarm() {
        session?.disarm()
    }

    private func deliver(_ command: SnippetSuggestionKeys.Command, from source: Session) {
        guard source === session else { return }
        onCommand?(command)
    }

    /// One installed tap and the thread that serves it, so a busy main thread never stalls typing.
    fileprivate final class Session: Sendable {
        // Core Foundation allows cross-thread port and run-loop calls; only the worker runs it.
        private struct Installation: @unchecked Sendable {
            let port: CFMachPort
            var runLoop: CFRunLoop?
        }

        private struct State {
            var keys = SnippetSuggestionKeys()
            var installation: Installation?
            var isRunning = true
            var isEnabled = false

            /// Enabled only while the keys need events: no list, no keystroke through here.
            mutating func syncEnabled() {
                let wanted = isRunning && keys.needsEvents
                guard wanted != isEnabled, let port = installation?.port else { return }
                CGEvent.tapEnable(tap: port, enable: wanted)
                isEnabled = CGEvent.tapIsEnabled(tap: port)
            }
        }

        private let state = Mutex(State())
        private let syntheticEventTag: Int64
        private let deliver: @MainActor @Sendable (Session, SnippetSuggestionKeys.Command) -> Void

        init?(
            syntheticEventTag: Int64,
            deliver: @escaping @MainActor @Sendable (Session, SnippetSuggestionKeys.Command) -> Void
        ) {
            self.syntheticEventTag = syntheticEventTag
            self.deliver = deliver
            let events: CGEventMask =
                (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
            guard
                let port = CGEvent.tapCreate(
                    tap: .cghidEventTap,
                    place: .headInsertEventTap,
                    options: .defaultTap,
                    eventsOfInterest: events,
                    callback: snippetSuggestionKeyTapCallback,
                    userInfo: Unmanaged.passUnretained(self).toOpaque())
            else { return nil }
            CGEvent.tapEnable(tap: port, enable: false)
            state.withLock { $0.installation = Installation(port: port) }
            let thread = Thread { [self] in run() }
            thread.name = "com.tinycast.snippet-suggestions"
            thread.qualityOfService = .userInteractive
            thread.start()
        }

        func arm(generation: UInt64) -> Bool {
            state.withLock { state in
                guard state.isRunning else { return false }
                state.keys.arm(generation: generation)
                state.syncEnabled()
                guard state.isEnabled else {
                    state.keys.disarm()
                    return false
                }
                return true
            }
        }

        func disarm() {
            state.withLock { state in
                state.keys.disarm()
                state.syncEnabled()
            }
        }

        func stop() {
            state.withLock { state in
                state.isRunning = false
                state.keys.disarm()
                state.keys.forgetHeldKeys()
                state.syncEnabled()
                guard let runLoop = state.installation?.runLoop else { return }
                // A queued stop also covers closing before the worker enters its run loop.
                CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) {
                    CFRunLoopStop(CFRunLoopGetCurrent())
                }
                CFRunLoopWakeUp(runLoop)
            }
        }

        private func run() {
            autoreleasepool {
                guard let port = state.withLock({ $0.installation })?.port else { return }
                defer {
                    CGEvent.tapEnable(tap: port, enable: false)
                    CFMachPortInvalidate(port)
                }
                guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0),
                    let runLoop = CFRunLoopGetCurrent()
                else { return }
                CFRunLoopAddSource(runLoop, source, .defaultMode)
                defer { CFRunLoopRemoveSource(runLoop, source, .defaultMode) }
                let shouldRun = state.withLock { state in
                    guard state.isRunning else { return false }
                    state.installation = Installation(port: port, runLoop: runLoop)
                    return true
                }
                guard shouldRun else { return }
                CFRunLoopRun()
            }
        }

        func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
            let unchanged = Unmanaged.passUnretained(event)
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                state.withLock { state in
                    state.isEnabled = false
                    state.keys.forgetHeldKeys()
                    state.syncEnabled()
                }
                return unchanged
            }
            guard type == .keyDown || type == .keyUp else { return unchanged }
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            let isSynthetic = event.getIntegerValueField(.eventSourceUserData) == syntheticEventTag
            let decision = state.withLock { state -> SnippetSuggestionKeys.Decision in
                guard state.isRunning else { return .pass }
                let decision = state.keys.decide(
                    keyCode: keyCode, flags: event.flags, isKeyDown: type == .keyDown,
                    isSynthetic: isSynthetic)
                state.syncEnabled()
                return decision
            }
            switch decision {
            case .pass, .disarmAndPass:
                return unchanged
            case .swallow(let command):
                if let command {
                    Task { @MainActor [self] in deliver(self, command) }
                }
                return nil
            }
        }
    }
}
