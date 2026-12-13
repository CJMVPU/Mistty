import Foundation
import GhosttyKit

nonisolated enum BindingTrigger {
    private static let modifiers: [String: ghostty_input_mods_e] = [
        "shift": GHOSTTY_MODS_SHIFT, "ctrl": GHOSTTY_MODS_CTRL, "control": GHOSTTY_MODS_CTRL,
        "alt": GHOSTTY_MODS_ALT, "opt": GHOSTTY_MODS_ALT, "option": GHOSTTY_MODS_ALT,
        "super": GHOSTTY_MODS_SUPER, "cmd": GHOSTTY_MODS_SUPER, "command": GHOSTTY_MODS_SUPER,
        "caps_lock": GHOSTTY_MODS_CAPS, "num_lock": GHOSTTY_MODS_NUM,
    ]

    static func standardModifier(_ name: String?) -> UInt16? {
        guard let name, let key = modifiers[name], key != GHOSTTY_MODS_CAPS, key != GHOSTTY_MODS_NUM else { return nil }
        return UInt16(key.rawValue)
    }

    private static let legacyKeys: [String: ghostty_input_trigger_s] = {
        var keys: [String: ghostty_input_trigger_s] = [:]
        for (digit, word) in ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"].enumerated() {
            keys[word] = unicode(UInt32(48 + digit))
            keys["physical:" + word] = physical(PhysicalKey.bindingNames["digit_\(digit)"]!)
        }
        keys["plus"] = unicode(43)
        keys["apostrophe"] = unicode(39)
        keys["physical:apostrophe"] = physical(PhysicalKey.quote.protocolID)
        var aliases = [
            "grave_accent": "backquote", "left_bracket": "bracket_left", "right_bracket": "bracket_right",
            "up": "arrow_up", "down": "arrow_down", "left": "arrow_left", "right": "arrow_right",
        ]
        for suffix in ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "add", "subtract", "multiply", "divide",
                       "decimal", "enter", "equal", "separator", "left", "right", "up", "down", "page_up", "page_down",
                       "home", "end", "insert", "delete", "begin"] {
            aliases["kp_" + suffix] = "numpad_" + suffix
        }
        for side in ["left", "right"] {
            for modifier in ["shift", "control", "alt", "super"] {
                aliases[side + "_" + modifier] = (modifier == "super" ? "meta" : modifier) + "_" + side
            }
        }
        for (alias, name) in aliases {
            let key = physical(PhysicalKey.bindingNames[name]!)
            keys[alias] = key
            keys["physical:" + alias] = key
        }
        return keys
    }()

    private static func physical(_ code: UInt32) -> ghostty_input_trigger_s {
        .init(tag: GHOSTTY_TRIGGER_PHYSICAL, key: .init(physical: .init(rawValue: code)), mods: GHOSTTY_MODS_NONE)
    }

    private static func unicode(_ code: UInt32) -> ghostty_input_trigger_s {
        .init(tag: GHOSTTY_TRIGGER_UNICODE, key: .init(unicode: code), mods: GHOSTTY_MODS_NONE)
    }

    static func read(_ bytes: UnsafeBufferPointer<UInt8>) -> ghostty_input_trigger_s? {
        guard !bytes.isEmpty else { return nil }
        var result = physical(0)
        var mods: UInt32 = 0
        var offset = 0
        while offset < bytes.count {
            let end = bytes[offset...].firstIndex(of: 43) ?? bytes.count
            let part = UnsafeBufferPointer(rebasing: bytes[offset..<end])
            offset = end + 1
            let name = String(validating: part, as: UTF8.self)
            if let name, let modifier = modifiers[name] {
                guard mods & modifier.rawValue == 0 else { return nil }
                mods |= modifier.rawValue
                continue
            }
            guard result.tag == GHOSTTY_TRIGGER_PHYSICAL, result.key.physical == GHOSTTY_KEY_UNIDENTIFIED else { return nil }
            if part.isEmpty {
                result = unicode(43)
            } else if let cp = BindingKeyMatch.singleScalar(part) {
                result = unicode(cp)
            } else if let name, let key = physicalKey(name) {
                result = physical(key)
            } else if name == "catch_all" {
                result = .init(tag: GHOSTTY_TRIGGER_CATCH_ALL, key: .init(unicode: 0), mods: GHOSTTY_MODS_NONE)
            } else if let name, let alias = legacyKeys[name] {
                result = alias
            } else {
                return nil
            }
        }
        result.mods = .init(rawValue: mods)
        return result
    }

    /// W3C spelling first tries the entire ASCII name lowercased (e.g. F12).
    /// CamelCase and digit boundaries map KeyA or Numpad1 to key_a or numpad_1.
    private static func physicalKey(_ name: String) -> UInt32? {
        let bytes = name.utf8
        guard bytes.count <= 128, bytes.allSatisfy({ $0 < 128 }) else { return nil }
        if let key = PhysicalKey.bindingNames[name.lowercased()] { return key }
        var normalized: [UInt8] = []
        for byte in bytes {
            switch byte {
            case 97...122: normalized.append(byte)
            case 65...90, 48...57:
                if !normalized.isEmpty { normalized.append(95) }
                normalized.append(byte >= 65 ? byte + 32 : byte)
            default: return nil
            }
        }
        return PhysicalKey.bindingNames[String(validating: normalized, as: UTF8.self)!]
    }
}

/// The default names and their order are part of the executable. All generations
/// share the immutable decoded triggers, including concurrent first use.
nonisolated private final class DefaultBindingTriggers: @unchecked Sendable {
    static let shared = DefaultBindingTriggers()
    private let lock = NSLock()
    private var decoded: [ghostty_input_trigger_s]?

    func fill(_ names: UnsafeBufferPointer<ghostty_launch_arg_s>, into output: UnsafeMutablePointer<ghostty_input_trigger_s>) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if decoded == nil {
            var values: [ghostty_input_trigger_s] = []
            values.reserveCapacity(names.count)
            for name in names {
                guard let parsed = BindingTrigger.read(.init(start: name.bytes, count: name.count)) else { return false }
                values.append(parsed)
            }
            decoded = values
        }
        guard let decoded, decoded.count == names.count else { return false }
        decoded.withUnsafeBufferPointer { output.update(from: $0.baseAddress!, count: $0.count) }
        return true
    }
}
