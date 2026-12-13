import Foundation
import Synchronization

/// Serialize one-time grants with the reader. An approval arriving after
/// a terminal reset cannot reinstate a grant from the previous generation.
nonisolated final class KittyClipboardPermissions: Sendable {
    struct Decision: Sendable {
        let granted: Bool
        let generation: UInt64
    }

    private struct Grant {
        let password: Data
        var read: Bool
        var write: Bool
        var once: Bool
    }

    private struct State {
        var grants: [Grant] = []
        var generation: UInt64 = 0

        mutating func consume(_ password: Data, writing: Bool) -> Bool {
            guard !password.isEmpty, password.count <= 128,
                  let index = grants.firstIndex(where: { $0.password == password }) else { return false }
            let grant = grants[index]
            // Even a check in the wrong direction spends a one-time grant.
            if grant.once { grants.remove(at: index) }
            return writing ? grant.write : grant.read
        }

        mutating func remember(_ password: Data, writing: Bool, once: Bool) -> Bool {
            guard !password.isEmpty, password.count <= 128 else { return false }
            if let index = grants.firstIndex(where: { $0.password == password }) {
                if writing { grants[index].write = true } else { grants[index].read = true }
                if !once { grants[index].once = false }
            } else {
                if grants.count == 32 { grants.removeFirst() }
                // Bound the retained allocation even for a small slice of a larger packet.
                let owned = password.withUnsafeBytes { Data($0) }
                grants.append(Grant(password: owned, read: !writing, write: writing, once: once))
            }
            return true
        }
    }

    private let state = Mutex(State())

    func reset() {
        state.withLock { $0 = State(generation: $0.generation &+ 1) }
    }

    func check(_ password: Data, writing: Bool, listingOnly: Bool = false) -> Decision {
        state.withLock { value in
            let granted = !listingOnly && value.consume(password, writing: writing)
            return Decision(granted: granted, generation: value.generation)
        }
    }

    func valid(_ decision: Decision) -> Bool {
        state.withLock { $0.generation == decision.generation }
    }

    @discardableResult
    func remember(_ password: Data, writing: Bool, generation: UInt64, once: Bool = false) -> Bool {
        state.withLock { value in
            guard value.generation == generation else { return false }
            return value.remember(password, writing: writing, once: once)
        }
    }

    func pastePassword() -> Data? {
        let alphabet = Array("23456789abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ".utf8)
        var generator = SystemRandomNumberGenerator()
        let password = Data((0..<22).map { _ in alphabet.randomElement(using: &generator)! })
        let generation = state.withLock { $0.generation }
        return remember(password, writing: false, generation: generation, once: true) ? password : nil
    }
}
