import Darwin

/// Resident records stay contiguous for frame ticks, number lookup and eviction.
/// A nonempty hash slot packs its dense index plus one above its 32-bit image ID.
nonisolated extension KittyResidentImages {
    @inline(__always)
    private func home(_ id: UInt32) -> Int {
        // Multiply by the golden-ratio constant and take the high bits. This also
        // distributes consecutive client IDs without clustering their probe chains.
        Int((UInt64(id) &* 0x9e3779b97f4a7c15) >> capacity.leadingZeroBitCount)
    }

    @inline(__always)
    private func position(_ id: UInt32) -> Int {
        var slot = home(id)
        let mask = capacity * 2 - 1
        while slots[slot] != 0 && UInt32(truncatingIfNeeded: slots[slot]) != id {
            slot = (slot + 1) & mask
        }
        return slot
    }

    @inline(__always)
    private static func entry(_ id: UInt32, at index: Int) -> UInt64 {
        UInt64(index + 1) << 32 | UInt64(id)
    }

    func index(of id: UInt32) -> Int {
        guard count != 0 else { return -1 }
        return Int(slots[position(id)] >> 32) - 1
    }

    func occupied(from first: UInt32, count limit: Int) -> Int {
        for offset in 0..<limit where index(of: first &+ UInt32(truncatingIfNeeded: offset)) < 0 {
            return offset
        }
        return limit
    }

    private static func byteCount(_ capacity: Int) -> Int {
        capacity * (MemoryLayout<KittyResidentImage>.stride + 2 * MemoryLayout<UInt64>.stride) + ((capacity + 63) / 64) * MemoryLayout<UInt64>.stride
    }

    mutating func release(allocator: KittyImageAllocator) {
        if capacity != 0 { allocator.release(records, Self.byteCount(capacity)) }
        self = .init()
    }

    mutating func reserve(_ minimum: Int, allocator: KittyImageAllocator) -> Bool {
        guard minimum >= 0 && minimum <= Int(UInt32.max) else { return false }
        if minimum <= capacity { return true }
        var next = max(4, capacity)
        while next < minimum { next *= 2 }
        guard let buffer = allocator.allocate(Self.byteCount(next)) else { return false }
        let values = buffer.bindMemory(to: KittyResidentImage.self, capacity: next)
        let buckets = (buffer + next * MemoryLayout<KittyResidentImage>.stride).bindMemory(to: UInt64.self, capacity: 2 * next)
        buckets.initialize(repeating: 0, count: 2 * next)
        let wordCount = (next + 63) / 64
        let activity = (UnsafeMutableRawPointer(buckets) + 2 * next * MemoryLayout<UInt64>.stride).bindMemory(to: UInt64.self, capacity: wordCount)
        activity.initialize(repeating: 0, count: wordCount)
        let replacement = KittyResidentImages(records: values, slots: buckets, animated: activity, count: count, capacity: next)
        if count != 0 {
            memcpy(values, records, count * MemoryLayout<KittyResidentImage>.stride)
            memcpy(activity, animated, ((count + 63) / 64) * MemoryLayout<UInt64>.stride)
            for index in 0..<count {
                let id = values[index].id
                buckets[replacement.position(id)] = Self.entry(id, at: index)
            }
        }
        if capacity != 0 { allocator.release(records, Self.byteCount(capacity)) }
        self = replacement
        return true
    }

    // Only table operations change the association between a record and its
    // animation. The clock skips 64 static images per empty word.
    func setAnimated(_ enabled: Bool, at index: Int) {
        let bit = UInt64(1) << (index & 63)
        if enabled { animated[index >> 6] |= bit } else { animated[index >> 6] &= ~bit }
    }

    func attach(_ animation: UnsafeMutablePointer<KittyAnimationRecord>, to image: UnsafeMutablePointer<KittyResidentImage>) {
        image.pointee.animation = animation
        setAnimated(true, at: records.distance(to: image))
    }

    /// The caller reserves before performing an eviction, then installs the record.
    mutating func insertAssumingCapacity(_ id: UInt32) -> Int {
        let slot = position(id)
        let existing = slots[slot]
        if existing != 0 { return Int(existing >> 32) - 1 }
        precondition(count < capacity && count < Int(UInt32.max))
        let index = count
        records[index].id = id
        slots[slot] = Self.entry(id, at: index)
        count += 1
        return index
    }

    mutating func remove(_ id: UInt32) -> Bool {
        guard count != 0 else { return false }
        var hole = position(id)
        let removed = slots[hole]
        guard removed != 0 else { return false }

        let index = Int(removed >> 32) - 1
        count -= 1
        if count != index {
            let moved = records[count]
            records[index] = moved
            setAnimated(moved.animation != nil, at: index)
            slots[position(moved.id)] = Self.entry(moved.id, at: index)
        }
        setAnimated(false, at: count)
        // Move each displaced slot back if its probe crosses the hole.
        // This preserves lookup after arbitrary churn without tombstones.
        let mask = capacity * 2 - 1
        var scan = (hole + 1) & mask
        while slots[scan] != 0 {
            let origin = home(UInt32(truncatingIfNeeded: slots[scan]))
            if ((scan - origin) & mask) > ((hole - origin) & mask) {
                slots[hole] = slots[scan]
                hole = scan
            }
            scan = (scan + 1) & mask
        }
        slots[hole] = 0
        return true
    }
}
