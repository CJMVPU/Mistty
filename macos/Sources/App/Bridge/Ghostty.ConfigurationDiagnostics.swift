import Darwin
import GhosttyKit

nonisolated extension ghostty_config_diagnostics_s {
    /// Each row owns one block for its three strings. Appending may move the
    /// row array while pointers to the strings stay valid until disposal.
    mutating func append(_ item: ghostty_diagnostic_s) -> Bool {
        let size = item.key_len + item.detail_len + item.source_len + 3
        guard let storage = malloc(size)?.bindMemory(to: CChar.self, capacity: size) else { return false }
        if count == capacity {
            let next = max(4, capacity * 2)
            guard let allocation = realloc(entries, next * MemoryLayout<ghostty_diagnostic_s>.stride) else {
                free(storage)
                return false
            }
            entries = allocation.bindMemory(to: ghostty_diagnostic_s.self, capacity: next)
            capacity = next
        }
        var destination = storage
        func copy(_ source: UnsafePointer<CChar>?, count: Int) -> UnsafePointer<CChar> {
            let start = destination
            if count > 0 { destination.initialize(from: source!, count: count) }
            destination[count] = 0
            destination += count + 1
            return UnsafePointer(start)
        }
        var owned = item
        owned.key = copy(item.key, count: item.key_len)
        owned.detail = copy(item.detail, count: item.detail_len)
        if item.source != nil { owned.source = copy(item.source, count: item.source_len) }
        entries[count] = owned
        count += 1
        return true
    }

    mutating func release() {
        for index in 0..<count { free(UnsafeMutablePointer(mutating: entries[index].key)) }
        free(entries)
        self = .init()
    }
}
