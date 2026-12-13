import Foundation
import GhosttyKit

/// One tree per configuration generation. Edits finish before the application
/// publishes the configuration. Menu lookup and event handling share its nodes.
nonisolated final class NativeBindingSet {
    static let fold: BindingCodepointFold = { TerminalUnicode.shared.fold($0) }
    typealias Entry = ConfigurationKeyBindings.Entry
    typealias Key = BindingChildren.Key
    typealias Trigger = ghostty_input_trigger_s
    typealias Handle = Unmanaged<NativeBindingSet>?

    let root = Node()
    private(set) var tables: [[UInt8]: Node] = [:]
    private var order: [[UInt8]] = []
    private var last: (Node, Int, Entry)?

    static func read(_ config: ghostty_config_t) -> NativeBindingSet {
        let address = ConfigurationStorage.fieldAddress("keybind", in: config)
        return address.load(as: Handle.self)!.takeUnretainedValue()
    }

    init(preset: Bool) {
        if preset {
            for var line in Self.defaults {
                let status = line.withUTF8 { install($0, in: root) }
                precondition(status == 0, "Invalid default binding \(line)")
            }
        }
    }

    static func configure(_ bytes: UnsafeBufferPointer<UInt8>, slot: UnsafeMutablePointer<Handle>) -> Int32 {
        if bytes.isEmpty || bytes.elementsEqual("clear".utf8) {
            let replacement = NativeBindingSet(preset: bytes.isEmpty)
            slot.pointee?.release()
            slot.pointee = .passRetained(replacement)
            return 0
        }
        return slot.pointee!.takeUnretainedValue().configure(bytes)
    }

    private func configure(_ bytes: UnsafeBufferPointer<UInt8>) -> Int32 {
        let trigger = bytes.prefix { $0 != 61 }
        guard let slash = trigger.firstIndex(of: 47), slash > 0,
              !trigger[..<slash].contains(where: { $0 == 43 || $0 == 62 }) else {
            return install(bytes, in: root)
        }
        let name = Array(trigger[..<slash])
        let binding = UnsafeBufferPointer(rebasing: bytes[(slash + 1)...])
        if tables[name] == nil { order.append(name) }
        if binding.isEmpty {
            tables[name] = Node()
            last = nil
            return 0
        }
        let table = tables[name, default: Node()]
        tables[name] = table
        guard !binding.starts(with: "chain=".utf8) else { return 4 }
        return install(binding, in: table)
    }

    private func install(_ bytes: UnsafeBufferPointer<UInt8>, in table: Node) -> Int32 {
        var failure: Int32 = 4
        let ok = BindingDefinition.read(bytes) { row in
            let input = Array(row.action)
            guard let action = ParsedBindingAction(input) else {
                let name = input.prefix { $0 != 58 }
                let kind = String(bytes: name, encoding: .utf8).flatMap(BindingCommand.Kind.init(rawValue:))
                if !name.isEmpty && (kind == nil || kind == .cursorKey) { failure = 15 }
                return false
            }
            if row.chain {
                guard action.command.kind != .unbind, let (parent, index, leaf) = last else { return false }
                if leaf.actions.count == 1 { parent.index.chain(at: index) }
                leaf.actions.append(action.command)
                leaf.names.append(action.canonical)
                return true
            }
            let triggers = row.triggers
            guard !triggers.isEmpty, triggers.count == 1 || row.flags & 6 == 0 else { return false }
            last = nil
            var node = table
            var ancestors: [(Node, Trigger)] = []
            let unbind = action.command.kind == .unbind
            for trigger in triggers.dropLast() {
                let key = Self.key(trigger)
                if let next = node.table.entries[key]?.branch {
                    if unbind { ancestors.append((node, trigger)) }
                    node = next
                } else if unbind {
                    // Removing a suffix below a leaf historically moves the
                    // existing leaf to the end of the shortcut fallback order.
                    if let existing = node.remove(trigger) {
                        let leaf = Entry(trigger, flags: UInt8(existing.flags.rawValue))
                        leaf.actions = existing.actions
                        leaf.names = existing.names
                        _ = node.put(leaf, trigger: trigger)
                    }
                    return true
                } else {
                    _ = node.remove(trigger)
                    let leader = Entry(trigger, flags: 1)
                    let child = Node()
                    leader.branch = child
                    _ = node.put(leader, trigger: trigger)
                    node = child
                }
            }
            let trigger = triggers.last!
            if unbind {
                _ = node.remove(trigger)
                while node.table.entries.isEmpty, let (parent, key) = ancestors.popLast() {
                    _ = parent.remove(key)
                    node = parent
                }
            } else {
                let original = node.table.entries[Self.key(trigger)]?.trigger ?? trigger
                let leaf = Entry(original, flags: row.flags)
                leaf.actions = [action.command]
                leaf.names = [action.canonical]
                last = (node, node.put(leaf, trigger: trigger), leaf)
            }
            return true
        }
        return ok ? 0 : failure
    }

    static func key(_ trigger: Trigger) -> Key {
        Key(tag: trigger.tag, key: trigger.key.unicode, mods: trigger.mods.rawValue, fold: fold)
    }

    final class Node {
        let table = ConfigurationKeyBindings.Table()
        let index = BindingChildren()

        func put(_ entry: Entry, trigger: Trigger) -> Int {
            let key = NativeBindingSet.key(trigger)
            let position = index.position(key) ?? index.append(key, trigger: trigger)
            table.entries[key] = entry
            if let action = entry.actions.first {
                index.setAction(action.amount.isNaN ? nil : entry.names.first, at: position, trigger: trigger,
                                eligible: !entry.flags.contains(.performable))
                if entry.actions.count > 1 { index.chain(at: position) }
            }
            return position
        }

        func remove(_ trigger: Trigger) -> Entry? {
            let key = NativeBindingSet.key(trigger)
            guard index.remove(key, stride: 0, trigger: trigger) else { return nil }
            return table.entries.removeValue(forKey: key)
        }

        func matches(_ other: Node) -> Bool {
            guard table.entries.count == other.table.entries.count else { return false }
            return table.entries.allSatisfy { key, entry in
                guard let right = other.table.entries[key], entry.flags == right.flags, entry.names == right.names,
                      !entry.actions.contains(where: { $0.amount.isNaN }) else { return false }
                if let child = entry.branch, let peer = right.branch { return child.matches(peer) }
                return entry.branch == nil && right.branch == nil
            }
        }

        func write(_ prefix: [UInt8], docs: Bool, into sink: ConfigurationOutput) throws {
            for key in index.keys {
                let entry = table.entries[key]!
                if docs { try sink.append(CollectionOfOne(10)) }
                let path = prefix + NativeBindingSet.spelling(entry.trigger).utf8
                guard path.count <= 1024 else { throw ConfigurationStorage.ParseFailure(name: "OutOfMemory") }
                if let child = entry.branch {
                    try child.write(path + [62], docs: false, into: sink)
                } else {
                    for (i, action) in entry.names.enumerated() {
                        let lhs = i == 0 ? path : Array("chain".utf8)
                        guard lhs.count + 1 + action.count <= 1024 else { throw ConfigurationStorage.ParseFailure(name: "OutOfMemory") }
                        try sink.entry("keybind", value: lhs + [61] + action)
                    }
                }
            }
        }
    }

    private static let names = Dictionary(uniqueKeysWithValues: PhysicalKey.bindingNames.map { ($1, $0) })

    private static func spelling(_ trigger: Trigger) -> String {
        var result = ""
        for (mask, prefix) in [(GHOSTTY_MODS_SUPER, "super+"), (GHOSTTY_MODS_CTRL, "ctrl+"),
                               (GHOSTTY_MODS_ALT, "alt+"), (GHOSTTY_MODS_SHIFT, "shift+")] where trigger.mods.rawValue & mask.rawValue != 0 {
            result += prefix
        }
        switch trigger.tag {
        case GHOSTTY_TRIGGER_PHYSICAL: result += names[trigger.key.physical.rawValue]!
        case GHOSTTY_TRIGGER_UNICODE: result.unicodeScalars.append(Unicode.Scalar(trigger.key.unicode)!)
        default: result += "catch_all"
        }
        return result
    }

    func matches(_ other: NativeBindingSet) -> Bool {
        root.matches(other.root) && tables.count == other.tables.count && tables.allSatisfy { name, table in
            guard let peer = other.tables[name] else { return false }
            return table.matches(peer)
        }
    }

    func write(docs: Bool, into sink: ConfigurationOutput) throws {
        if root.table.entries.isEmpty && tables.isEmpty { return try sink.entry("keybind", value: [UInt8]()) }
        try root.write([], docs: docs, into: sink)
        for name in order { try tables[name]!.write(name + [47], docs: false, into: sink) }
    }
}
