import Foundation
import GhosttyKit

/// Configuration owns immutable tables. Each pane owns only the active path,
/// one-shot overrides and the bytes to replay if a sequence fails.
@MainActor final class SessionKeys {
    typealias Table = ConfigurationKeyBindings.Table
    typealias Match = (entry: ConfigurationKeyBindings.Entry, pop: Bool)
    struct Trigger: Equatable {
        let physical, unshifted, mods: UInt32
        init(_ key: ghostty_input_key_s) {
            physical = key.physical_key.rawValue
            unshifted = key.unshifted_codepoint
            mods = key.mods.rawValue & 15
        }
    }

    var bindings: ConfigurationKeyBindings?
    var stack: [(table: Table, once: Bool)] = []
    var sequence: Table?
    var pending: [[UInt8]] = []
    var consumed: Trigger?

    func match(_ key: ghostty_input_key_s) -> Match? {
        guard let bindings else { return nil }
        if let sequence { return bindings.lookup(key, in: sequence).map { ($0, false) } }
        for i in stack.indices.reversed() {
            let frame = stack[i]
            if let entry = bindings.lookup(key, in: frame.table) {
                return (entry, frame.once && i == stack.count - 1)
            }
        }
        return bindings.lookup(key, in: bindings.root).map { ($0, false) }
    }

    var ignoresFallback: Bool {
        guard let bindings else { return false }
        for frame in stack.reversed() {
            if let entry = bindings.catchAll(in: frame.table) { return entry.ignores }
        }
        return bindings.catchAll(in: bindings.root)?.ignores == true
    }
}

@MainActor extension Ghostty.Surface {
    func activateTable(_ name: [UInt8], once: Bool) -> Bool {
        let keys = callbackContext.keys
        guard keys.stack.count < 8, let table = keys.bindings?.tables[name], keys.stack.last?.table !== table else { return false }
        keys.stack.append((table, once))
        callbackContext.view?.updateKeyTable(.activate(name: String(bytes: name, encoding: .utf8) ?? ""))
        return true
    }

    func deactivateTables(all: Bool) -> Bool {
        let keys = callbackContext.keys
        guard !keys.stack.isEmpty else { return false }
        if all { keys.stack.removeAll() } else { keys.stack.removeLast() }
        callbackContext.view?.updateKeyTable(all ? .deactivateAll : .deactivate)
        return true
    }

    func endSequence(flush: Bool) {
        let keys = callbackContext.keys
        keys.sequence = nil
        let packets = keys.pending
        keys.pending.removeAll()
        if flush {
            for packet in packets { packet.withUnsafeBufferPointer(sendBindingBytes) }
        }
        callbackContext.view?.endKeySequence()
    }

    /// nil requests the normal terminal encoder. false returns the event to AppKit.
    func dispatchBindingKey(_ key: ghostty_input_key_s) -> Bool? {
        let keys = callbackContext.keys
        let trigger = SessionKeys.Trigger(key)
        if key.action == GHOSTTY_ACTION_RELEASE { return keys.consumed == trigger ? true : nil }
        guard let match = keys.match(key) else {
            guard keys.sequence != nil, !key.physical_key.modifier else { return nil }
            let ignore = keys.ignoresFallback
            endSequence(flush: !ignore)
            return ignore ? false : nil
        }
        if match.pop { _ = deactivateTables(all: false) }
        let entry = match.entry
        if let next = entry.child {
            _ = dispatchTerminalKey(key, deferSequence: true)
            keys.sequence = next
            if let shortcut = Ghostty.keyboardShortcut(for: entry.trigger) {
                callbackContext.view?.continueKeySequence(shortcut)
            }
            return true
        }

        keys.consumed = nil
        keys.sequence = nil
        let broadcast = entry.flags.contains(.all) || entry.flags.contains(.global)
        var performed = false
        if broadcast {
            for command in entry.actions { app.dispatchBinding(.init(command)) }
            guard app.containsSession(callbackContext) else { return true }
            performed = true
        } else {
            // Do not short circuit. Later actions may change the configuration.
            for command in entry.actions { performed = perform(binding: command) || performed }
        }
        if performed && entry.actions.contains(where: \.closesPane) { return true }
        if performed && entry.ignores {
            endSequence(flush: false)
            return false
        }
        let consume = broadcast || (entry.flags.contains(.consumed) && (performed || !entry.flags.contains(.performable)))
        endSequence(flush: !consume)
        if consume { keys.consumed = trigger }
        return consume ? true : nil
    }
}
