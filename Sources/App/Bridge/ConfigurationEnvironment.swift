/// Overrides keep insertion order for display and process launch. Matching is bytewise
/// and independent of the order in which the keys were assigned.
nonisolated struct ConfigurationEnvironment: Equatable {
    private(set) var entries = [LaunchVariable]()

    mutating func assign(_ bytes: UnsafeBufferPointer<UInt8>) -> OptionAssignment {
        if bytes.isEmpty { entries.removeAll(); return .success }
        guard let equal = bytes.firstIndex(of: 61) else { return .valueRequired }
        func trim(_ bytes: Slice<UnsafeBufferPointer<UInt8>>) -> Slice<UnsafeBufferPointer<UInt8>> {
            var first = bytes.startIndex, end = bytes.endIndex
            func whitespace(_ byte: UInt8) -> Bool { byte == 32 || (9...13).contains(byte) }
            while first < end && whitespace(bytes[first]) { first += 1 }
            while first < end && whitespace(bytes[end - 1]) { end -= 1 }
            return bytes[first..<end]
        }
        let key = trim(bytes[..<equal]), value = trim(bytes[(equal + 1)...])
        let index = entries.firstIndex { $0.key.elementsEqual(key) }
        if value.isEmpty {
            if let index { entries.remove(at: index) }
        } else {
            let entry = LaunchVariable(key: Array(key), value: Array(value))
            if let index { entries[index] = entry } else { entries.append(entry) }
        }
        return .success
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        let a = lhs.entries, b = rhs.entries
        guard a.count == b.count else { return false }
        if a == b { return true }
        let values = Dictionary(uniqueKeysWithValues: b.map { ($0.key, $0.value) })
        return a.allSatisfy { values[$0.key] == $0.value }
    }
}
