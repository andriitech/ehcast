import CoreGraphics
import Foundation

struct SnippetSuggestionKeys: Sendable {
    enum Intent: Equatable, Sendable {
        case moveUp
        case moveDown
        case accept
        case dismiss
    }

    struct Command: Equatable, Sendable {
        let intent: Intent
        let generation: UInt64
    }

    enum Decision: Equatable, Sendable {
        case pass
        case swallow(Command?)
        case disarmAndPass
    }

    // Virtual key codes from Carbon's Events.h, spelled out so the model stays Foundation-only.
    enum KeyCode {
        static let tab: Int64 = 0x30
        static let returnKey: Int64 = 0x24
        static let keypadEnter: Int64 = 0x4C
        static let escape: Int64 = 0x35
        static let downArrow: Int64 = 0x7D
        static let upArrow: Int64 = 0x7E
    }

    private(set) var armedGeneration: UInt64?
    /// Keys whose keyDown was taken, so their keyUp and autorepeat never reach the app either.
    private(set) var heldKeyCodes: Set<Int64> = []

    var isArmed: Bool { armedGeneration != nil }

    /// The tap must see events while armed, and afterwards until each taken key is released.
    var needsEvents: Bool { isArmed || !heldKeyCodes.isEmpty }

    mutating func arm(generation: UInt64) {
        armedGeneration = generation
    }

    mutating func disarm() {
        armedGeneration = nil
    }

    /// The system dropped events while the tap was off, so no pending keyUp is still coming.
    mutating func forgetHeldKeys() {
        heldKeyCodes.removeAll()
    }

    static func intent(keyCode: Int64, flags: CGEventFlags) -> Intent? {
        guard flags.isDisjoint(with: [.maskCommand, .maskControl, .maskAlternate, .maskShift]) else {
            return nil
        }
        switch keyCode {
        case KeyCode.upArrow: return .moveUp
        case KeyCode.downArrow: return .moveDown
        case KeyCode.tab, KeyCode.returnKey, KeyCode.keypadEnter: return .accept
        case KeyCode.escape: return .dismiss
        default: return nil
        }
    }

    mutating func decide(
        keyCode: Int64, flags: CGEventFlags, isKeyDown: Bool, isSynthetic: Bool
    ) -> Decision {
        guard !isSynthetic else { return .pass }
        guard isKeyDown else {
            return heldKeyCodes.remove(keyCode) == nil ? .pass : .swallow(nil)
        }
        let intent = Self.intent(keyCode: keyCode, flags: flags)
        let isRepeat = heldKeyCodes.contains(keyCode)
        // A held key's repeats stay ours whatever else is pressed; only its own keyUp releases it.
        guard let generation = armedGeneration else { return isRepeat ? .swallow(nil) : .pass }
        guard let intent else {
            if isRepeat { return .swallow(nil) }
            // The keystroke changes the buffer, so a Tab right behind it must not accept old rows.
            armedGeneration = nil
            return .disarmAndPass
        }
        heldKeyCodes.insert(keyCode)
        switch intent {
        case .moveUp, .moveDown:
            return .swallow(Command(intent: intent, generation: generation))
        case .accept, .dismiss:
            // One accept or dismiss per arming: a second press reaches the app, not a closed list.
            armedGeneration = nil
            return .swallow(isRepeat ? nil : Command(intent: intent, generation: generation))
        }
    }
}
