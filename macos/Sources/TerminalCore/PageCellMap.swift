// Sparse cell metadata in relocatable page storage. Each key is the byte offset of a cell.
nonisolated struct PageCellMap<Value: BitwiseCopyable> {
    private let metadata: UnsafeMutablePointer<UInt8>
    private let keys: UnsafeMutablePointer<UInt32>
    private let values: UnsafeMutablePointer<Value>
    let capacity: Int

    init(base: UnsafeMutableRawPointer, layout: PageCellMapLayout) {
        metadata = (base + Int(layout.metadata)).assumingMemoryBound(to: UInt8.self)
        keys = (base + Int(layout.keys)).assumingMemoryBound(to: UInt32.self)
        values = (base + Int(layout.values)).assumingMemoryBound(to: Value.self)
        capacity = Int(layout.capacity)
    }

    var size: UnsafeMutablePointer<UInt32> {
        (UnsafeMutableRawPointer(metadata) - 4).assumingMemoryBound(to: UInt32.self)
    }

    // Wyhash for a four-byte cell offset, seed zero. Keeping the original
    // probe sequence and fingerprint makes existing page images readable.
    private static func hash(_ key: UInt32) -> UInt64 {
        let secret0: UInt64 = 0xa0761d6478bd642f
        let secret1: UInt64 = 0xe7037ed1a0b428db
        let seed = secret0.multipliedFullWidth(by: secret1)
        let word = UInt64(key) | UInt64(key) << 32
        let pair = (word ^ secret1).multipliedFullWidth(by: word ^ seed.high ^ seed.low)
        let result = (pair.low ^ secret0 ^ 4).multipliedFullWidth(by: pair.high ^ secret1)
        return result.low ^ result.high
    }

    // A miss returns the first empty slot, unless every slot is occupied.
    private func probe(_ key: UInt32, hash: UInt64) -> Int? {
        guard capacity > 0 else { return nil }
        let marker = UInt8(hash >> 57) | 0x80
        let mask = capacity - 1
        var index = Int(truncatingIfNeeded: hash) & mask
        for _ in 0..<capacity {
            let byte = metadata[index]
            if byte == 0 { return index }
            if byte == marker, keys[index] == key { return index }
            index = (index + 1) & mask
        }
        return nil
    }

    private func slot(_ key: UInt32) -> Int? {
        guard let index = probe(key, hash: Self.hash(key)), metadata[index] != 0 else { return nil }
        return index
    }

    func insert(_ key: UInt32, _ value: Value) {
        let hash = Self.hash(key)
        let mask = capacity - 1
        var index = Int(truncatingIfNeeded: hash) & mask
        while metadata[index] != 0 { index = (index + 1) & mask }
        storeNew(key, value, hash: hash, at: index)
    }

    // The previous value, or nil for a fresh entry. At the load limit an
    // existing key is still replaceable, even in a completely full table.
    func update(_ key: UInt32, _ value: Value, limit: Int) -> (stored: Bool, previous: Value?) {
        let hash = Self.hash(key)
        guard let index = probe(key, hash: hash) else { return (false, nil) }
        if metadata[index] != 0 {
            let previous = values[index]
            values[index] = value
            return (true, previous)
        }
        guard Int(size.pointee) < limit else { return (false, nil) }
        storeNew(key, value, hash: hash, at: index)
        return (true, nil)
    }

    private func storeNew(_ key: UInt32, _ value: Value, hash: UInt64, at index: Int) {
        keys[index] = key
        values[index] = value
        metadata[index] = UInt8(hash >> 57) | 0x80
        size.pointee += 1
    }

    private func remove(at index: Int) {
        // Back-shift displaced keys until the first empty slot. A full table
        // needs an explicit bound because it has no empty sentinel.
        let mask = capacity - 1
        var hole = index
        var next = index
        for _ in 1..<capacity {
            next = (next + 1) & mask
            if metadata[next] == 0 { break }
            let key = keys[next]
            let home = Int(truncatingIfNeeded: Self.hash(key)) & mask
            if ((hole - home) & mask) < ((next - home) & mask) {
                metadata[hole] = metadata[next]
                keys[hole] = key
                values[hole] = values[next]
                hole = next
            }
        }
        metadata[hole] = 0
        size.pointee -= 1
    }

    func lookup(_ key: UInt32) -> Value? {
        slot(key).map { values[$0] }
    }

    func entry(_ key: UInt32) -> UnsafeMutablePointer<Value>? {
        slot(key).map { values + $0 }
    }

    func take(_ key: UInt32) -> Value? {
        guard let index = slot(key) else { return nil }
        let value = values[index]
        remove(at: index)
        return value
    }

    func move(from source: UInt32, to destination: UInt32) {
        let index = slot(source)!
        let value = values[index]
        remove(at: index)
        insert(destination, value)
    }
}
