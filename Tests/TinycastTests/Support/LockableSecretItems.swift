import Foundation
import Security
import Synchronization

@testable import Tinycast

/// In-memory Keychain items that fail every call while locked, as a locked login keychain does.
final class LockableSecretItems: ExtensionSecretItems {
    private struct State {
        var items: [UUID: String] = [:]
        var locked = false
        var reads = 0
    }

    private let state = Mutex(State())

    var isLocked: Bool {
        get { state.withLock { $0.locked } }
        set { state.withLock { $0.locked = newValue } }
    }

    var reads: Int { state.withLock { $0.reads } }

    func secret(for account: UUID) throws -> String? {
        try state.withLock { state in
            state.reads += 1
            guard !state.locked else { throw KeychainSecretStore.StoreError.keychain(errSecInteractionNotAllowed) }
            return state.items[account]
        }
    }

    func setSecret(_ secret: String, for account: UUID) throws {
        try state.withLock { state in
            guard !state.locked else { throw KeychainSecretStore.StoreError.keychain(errSecInteractionNotAllowed) }
            state.items[account] = secret
        }
    }

    func removeSecret(for account: UUID) throws {
        try state.withLock { state in
            guard !state.locked else { throw KeychainSecretStore.StoreError.keychain(errSecInteractionNotAllowed) }
            state.items[account] = nil
        }
    }

    func accounts() throws -> [UUID] {
        try state.withLock { state in
            guard !state.locked else { throw KeychainSecretStore.StoreError.keychain(errSecInteractionNotAllowed) }
            return Array(state.items.keys)
        }
    }
}
