import Darwin

// A placement's physical slot also determines its iteration order. Preserve
// the nine-byte key hash, first-tombstone probing and ordered rehash on growth.
nonisolated extension KittyPlacementTable {
    @inline(__always)
    private static func hash(_ key: KittyPlacementKey) -> UInt64 {
        let secret0: UInt64 = 0xa0761d6478bd642f
        let secret1: UInt64 = 0xe7037ed1a0b428db
        let seed = secret0.multipliedFullWidth(by: secret1)
        let image = UInt64(key.image), id = key.reference & 0xffff_ffff
        let tag: UInt64 = key.reference >> 32 == 0 ? 1 : 0
        // Wyhash, seed 0, over little-endian image ID, external flag, placement ID.
        let left = (image << 32) | ((id & 0xff_ffff) << 8) | tag
        let right = (id << 32) | (tag << 24) | (image >> 8)
        let pair = (left ^ secret1).multipliedFullWidth(by: right ^ seed.high ^ seed.low)
        let result = (pair.low ^ secret0 ^ 9).multipliedFullWidth(by: pair.high ^ secret1)
        return result.low ^ result.high
    }

    /// A hit is its physical slot. A miss is the complement of its insertion slot.
    @inline(__always)
    private func probe(_ key: KittyPlacementKey, hash: UInt64) -> Int {
        let mask = capacity - 1
        let mark = UInt8(hash >> 57) | 0x80
        var index = Int(truncatingIfNeeded: hash) & mask
        var tombstone = -1
        for _ in 0..<capacity {
            let slot = slots[index]
            if slot == 0 { return ~(tombstone < 0 ? index : tombstone) }
            if slot == mark, keys[index].image == key.image, keys[index].reference == key.reference { return index }
            if slot == 1 && tombstone < 0 { tombstone = index }
            index = (index + 1) & mask
        }
        // At most 80% of the slots hold records. Every remaining slot can be a tombstone.
        return ~tombstone
    }

    func index(of key: KittyPlacementKey) -> Int {
        guard count != 0 else { return -1 }
        return max(-1, probe(key, hash: Self.hash(key)))
    }

    private static var bytesPerSlot: Int {
        1 + MemoryLayout<KittyPlacementKey>.stride + MemoryLayout<KittyPlacementRecord>.stride
    }

    mutating func clear() {
        if capacity != 0 { memset(slots, 0, capacity) }
        count = 0
    }

    mutating func release(allocator: KittyImageAllocator) {
        if capacity != 0 { allocator.release(slots, capacity * Self.bytesPerSlot) }
        self = .init()
    }

    private mutating func grow(allocator: KittyImageAllocator) -> Bool {
        let next = max(8, capacity * 2)
        guard next <= Int(UInt32.max), let buffer = allocator.allocate(next * Self.bytesPerSlot) else { return false }
        let metadata = buffer.bindMemory(to: UInt8.self, capacity: next)
        metadata.initialize(repeating: 0, count: next)
        // capacity is always a multiple of 8, so both arrays are naturally aligned.
        let keyBytes = buffer + next
        let newKeys = keyBytes.bindMemory(to: KittyPlacementKey.self, capacity: next)
        let newValues = (keyBytes + next * MemoryLayout<KittyPlacementKey>.stride).bindMemory(to: KittyPlacementRecord.self, capacity: next)
        let replacement = KittyPlacementTable(slots: metadata, keys: newKeys, values: newValues, capacity: next, count: count)
        for old in 0..<capacity where slots[old] >= 0x80 {
            let key = keys[old]
            let hash = Self.hash(key)
            // Rehashing never encounters an equal key or tombstone in the new table.
            var index = Int(truncatingIfNeeded: hash) & (next - 1)
            while metadata[index] != 0 { index = (index + 1) & (next - 1) }
            metadata[index] = UInt8(hash >> 57) | 0x80
            newKeys[index] = key
            newValues[index] = values[old]
        }
        if capacity != 0 { allocator.release(slots, capacity * Self.bytesPerSlot) }
        self = replacement
        return true
    }

    mutating func getOrPut(_ key: KittyPlacementKey, allocator: KittyImageAllocator) -> (index: Int, existing: Bool)? {
        if count == capacity * 4 / 5 && !grow(allocator: allocator) {
            let existing = index(of: key)
            return existing < 0 ? nil : (existing, true)
        }
        let hash = Self.hash(key)
        let position = probe(key, hash: hash)
        if position >= 0 { return (position, true) }
        let slot = ~position
        keys[slot] = key
        slots[slot] = UInt8(hash >> 57) | 0x80
        count += 1
        return (slot, false)
    }

    mutating func remove(at index: Int) {
        slots[index] = 1
        count -= 1
    }
}
