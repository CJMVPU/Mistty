import Darwin

/// Node values contain backend action operands. Their allocation is sized by that
/// type's stride. Swift owns both the allocation and its insertion-ordered index.
nonisolated final class BindingChildren {
    struct Key: Hashable {
        let code: UInt64
        let kindAndModifiers: UInt32

        init(code: UInt64, kindAndModifiers: UInt32) {
            self.code = code
            self.kindAndModifiers = kindAndModifiers
        }

        init(tag: InputTriggerTag, key: UInt32, mods: UInt32, fold: BindingCodepointFold) {
            if tag != InputTriggerTag.unicode {
                code = UInt64(key)
            } else if key < 128 {
                code = UInt64((65...90).contains(key) ? key + 32 : key)
            } else {
                code = fold(key)
            }
            kindAndModifiers = tag.rawValue << 16 | mods
        }
    }

    private var positions: [Key: Int] = [:]
    private struct Child {
        let key: Key
        let trigger: KeyTrigger
        // NaN operands are valid single actions but have no reverse lookup key.
        var single = false
        var action: [UInt8]?
    }

    private struct Shortcut {
        let key: Key
        let trigger: KeyTrigger
    }

    private var ordered: [Child] = []
    private var shortcuts: [[UInt8]: Shortcut] = [:]
    private var shortcutOrder: [[UInt8]] = []
    private var capacity = 0
    private(set) var rows: UnsafeMutableRawPointer?

    deinit { free(rows) }

    static func borrow(_ pointer: UnsafeMutableRawPointer) -> BindingChildren {
        Unmanaged<Self>.fromOpaque(pointer).takeUnretainedValue()
    }

    func reserve(_ minimum: Int, stride: Int) -> Bool {
        if minimum <= capacity { return true }
        let next = max(4, minimum, capacity &* 2)
        let (size, overflow) = next.multipliedReportingOverflow(by: stride)
        guard !overflow, let replacement = realloc(rows, size) else { return false }
        rows = replacement
        positions.reserveCapacity(next)
        ordered.reserveCapacity(next)
        capacity = next
        return true
    }

    var keys: [Key] { ordered.map(\.key) }

    func position(_ key: Key) -> Int? { positions[key] }

    func append(_ key: Key, trigger: KeyTrigger) -> Int {
        let index = ordered.count
        precondition(rows == nil || index < capacity)
        positions[key] = index
        ordered.append(.init(key: key, trigger: trigger))
        return index
    }

    func remove(_ key: Key, stride: Int, trigger: KeyTrigger) -> Bool {
        guard let removed = positions.removeValue(forKey: key) else { return false }
        let action = ordered[removed].action
        let last = ordered.removeLast()
        if removed < ordered.count {
            ordered[removed] = last
            positions[last.key] = removed
            if let base = rows { memcpy(base + removed * stride, base + ordered.count * stride, stride) }
        }
        if let action { restore(action, replacing: trigger) }
        return true
    }

    func setAction(_ action: [UInt8]?, at row: Int, trigger: KeyTrigger, eligible: Bool) {
        let key = ordered[row].key
        if eligible, ordered[row].single, let previous = shortcutOrder.firstIndex(where: { shortcuts[$0]?.key == key }) {
            eraseShortcut(at: previous)
        }
        ordered[row].single = true
        ordered[row].action = action
        guard eligible, let action else { return }
        if shortcuts.updateValue(.init(key: key, trigger: trigger), forKey: action) == nil {
            shortcutOrder.append(action)
        }
    }

    func chain(at row: Int) {
        let child = ordered[row]
        ordered[row].single = false
        ordered[row].action = nil
        if let action = child.action { restore(action, replacing: child.trigger) }
    }

    private func restore(_ action: [UInt8], replacing old: KeyTrigger) {
        guard let current = shortcuts[action]?.trigger,
              current == old else { return }
        if let fallback = ordered.first(where: { $0.action == action }) {
            shortcuts[action] = .init(key: fallback.key, trigger: fallback.trigger)
        } else if let index = shortcutOrder.firstIndex(of: action) {
            eraseShortcut(at: index)
        }
    }

    private func eraseShortcut(at index: Int) {
        shortcuts.removeValue(forKey: shortcutOrder[index])
        let last = shortcutOrder.removeLast()
        if index < shortcutOrder.count { shortcutOrder[index] = last }
    }

    func shortcut(_ canonical: [UInt8]) -> KeyTrigger? { shortcuts[canonical]?.trigger }

    func copyShortcuts(from source: BindingChildren) {
        precondition(ordered.count == source.ordered.count)
        for i in ordered.indices {
            ordered[i].single = source.ordered[i].single
            ordered[i].action = source.ordered[i].action
        }
        shortcuts = source.shortcuts
        shortcutOrder = source.shortcutOrder
    }
}

typealias BindingCodepointFold = @convention(c) (UInt32) -> UInt64
