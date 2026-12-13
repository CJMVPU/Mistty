import Foundation
import GhosttyKit

/// Validate flags and parse all triggers before editing a node. The action
/// borrows the input bytes until the consumer returns.
nonisolated struct BindingDefinition {
    let triggers: [ghostty_input_trigger_s]
    let action: UnsafeBufferPointer<UInt8>
    let flags: UInt8
    let chain: Bool

    static func read(_ bytes: UnsafeBufferPointer<UInt8>, accept: (BindingDefinition) -> Bool) -> Bool {
        var offset = 0, flags: UInt8 = 1
        while let colon = bytes[offset...].firstIndex(of: 58) {
            let prefix = bytes[offset..<colon]
            if prefix.elementsEqual("unconsumed".utf8) {
                guard flags & 1 != 0 else { return false }
                flags &= ~1
            } else {
                let flag: UInt8
                if prefix.elementsEqual("all".utf8) { flag = 2 } else if prefix.elementsEqual("global".utf8) { flag = 4 } else if prefix.elementsEqual("performable".utf8) { flag = 8 } else { break }
                guard flags & flag == 0 else { return false }
                flags |= flag
            }
            offset = colon + 1
        }
        guard let separator = bytes[offset...].indices.first(where: { index in
            bytes[index] == 61 && (index + 1 == bytes.count || (bytes[index + 1] != 43 && bytes[index + 1] != 61))
        }) else { return false }
        let keys = UnsafeBufferPointer(rebasing: bytes[offset..<separator])
        let chain = keys.elementsEqual("chain".utf8)
        guard !chain || offset == 0 else { return false }
        let action = UnsafeBufferPointer(rebasing: bytes[(separator + 1)...])
        var triggers: [ghostty_input_trigger_s] = []
        if !chain {
            for part in keys.split(separator: 62, omittingEmptySubsequences: false) {
                guard let trigger = BindingTrigger.read(UnsafeBufferPointer(rebasing: part)) else {
                    // Actions are validated first, even if their accompanying trigger is invalid.
                    triggers.removeAll()
                    break
                }
                triggers.append(trigger)
            }
        }
        return accept(.init(triggers: triggers, action: action, flags: flags, chain: chain))
    }
}

/// The application shortcut table and every pane sequence/table probe the same
/// candidates. Physical keys take precedence over layout-dependent text.
nonisolated enum BindingKeyMatch {
    static func first<Value>(physical: UInt32, text: UnsafeBufferPointer<UInt8>, unshifted: UInt32, modifiers: UInt32,
                             lookup: (ghostty_input_trigger_tag_e, UInt32, UInt32) -> Value?) -> Value? {
        let mods = modifiers & (GHOSTTY_MODS_SHIFT.rawValue | GHOSTTY_MODS_CTRL.rawValue |
                                GHOSTTY_MODS_ALT.rawValue | GHOSTTY_MODS_SUPER.rawValue)
        if let value = lookup(GHOSTTY_TRIGGER_PHYSICAL, physical, mods) { return value }
        if let scalar = singleScalar(text), let value = lookup(GHOSTTY_TRIGGER_UNICODE, scalar, mods) { return value }
        if unshifted > 0, unshifted <= 0x1F_FFFF, let value = lookup(GHOSTTY_TRIGGER_UNICODE, unshifted, mods) { return value }
        return lookup(GHOSTTY_TRIGGER_CATCH_ALL, 0, mods) ?? (mods == 0 ? nil : lookup(GHOSTTY_TRIGGER_CATCH_ALL, 0, 0))
    }

    static func singleScalar(_ bytes: UnsafeBufferPointer<UInt8>) -> UInt32? {
        guard let first = bytes.first else { return nil }
        if first < 128 { return bytes.count == 1 ? UInt32(first) : nil }
        guard bytes.count <= 4, let text = String(validating: bytes, as: UTF8.self) else { return nil }
        var scalars = text.unicodeScalars.makeIterator()
        guard let scalar = scalars.next(), scalars.next() == nil else { return nil }
        return scalar.value
    }
}
