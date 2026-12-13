import GhosttyKit

nonisolated extension ghostty_config_key_remaps_s {
    struct Row: Equatable {
        let source, target: UInt16
        var spelling: String {
            func name(_ value: UInt16) -> String {
                let bit = (value & 15).trailingZeroBitCount
                let side = value & (64 << bit) == 0 ? "left_" : "right_"
                return side + ["shift", "ctrl", "alt", "super"][bit]
            }
            return name(source) + "=" + name(target)
        }
    }
    var rows: [Row] {
        withUnsafeBytes(of: sources) { sources in
            withUnsafeBytes(of: targets) { targets in
                let from = sources.bindMemory(to: UInt16.self), to = targets.bindMemory(to: UInt16.self)
                return (0..<count).map { .init(source: from[$0], target: to[$0]) }
            }
        }
    }
    private mutating func store(_ rows: [Row]) {
        withUnsafeMutableBytes(of: &sources) { bytes in
            let values = bytes.bindMemory(to: UInt16.self)
            for (i, row) in rows.enumerated() { values[i] = row.source }
        }
        withUnsafeMutableBytes(of: &targets) { bytes in
            let values = bytes.bindMemory(to: UInt16.self)
            for (i, row) in rows.enumerated() { values[i] = row.target }
        }
        count = rows.count
    }

    mutating func assign(_ bytes: UnsafeBufferPointer<UInt8>) -> Int32 {
        guard let equal = bytes.firstIndex(of: 61) else { return 1 }
        func modifier(_ bytes: Slice<UnsafeBufferPointer<UInt8>>) -> (key: UInt16, right: Bool?)? {
            let separator = bytes.firstIndex(of: 95)
            var right: Bool?
            if let separator, separator != bytes.startIndex {
                let side = bytes[..<separator]
                if side.elementsEqual("left".utf8) { right = false } else if side.elementsEqual("right".utf8) { right = true } else { return nil }
            }
            let name = separator.map { bytes[($0 + 1)...] } ?? bytes
            guard let bit = BindingTrigger.standardModifier(String(validating: name, as: UTF8.self)) else { return nil }
            return (bit, right)
        }
        guard let from = modifier(bytes[..<equal]), let to = modifier(bytes[(equal + 1)...]) else { return 2 }
        let target = to.key | (to.right == true ? to.key << 6 : 0)
        var next = rows
        for side in from.right.map({ [$0] }) ?? [false, true] {
            let source = from.key | (side ? from.key << 6 : 0)
            let row = Row(source: source, target: target)
            if let index = next.firstIndex(where: { $0.source == source }) { next[index] = row } else { next.append(row) }
        }
        store(next)
        return 0
    }

    mutating func order() {
        let current = rows
        // A right-sided entry precedes all earlier entries during the legacy insertion sort.
        store(current.reversed().filter { $0.source > 15 } + current.filter { $0.source <= 15 })
    }

    func matches(_ other: Self) -> Bool {
        let left = rows, right = other.rows
        return left.count == right.count && left.allSatisfy(right.contains)
    }
}
