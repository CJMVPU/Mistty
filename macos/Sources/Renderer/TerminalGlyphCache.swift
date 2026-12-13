import Darwin

nonisolated extension RenderGlyphKey {
    /// A grid fixes its metrics. Atlas location depends on the face, glyph,
    /// thickening and cell constraints. Zero is the empty bucket marker.
    fileprivate var identity: UInt64 {
        let options = UInt64(cell_width) | (thicken ? 4 : 0) | (UInt64(strength) << 3) | (UInt64(constraint) << 11)
        return (UInt64(glyph) | (UInt64(face) << 32) | (options << 48)) + 1
    }
}

/// One cache per font grid. The grid lock protects bucket borrows and rehashes.
nonisolated final class TerminalGlyphCache {
    private final class Buckets {
        let keys: UnsafeMutablePointer<UInt64>
        let values: UnsafeMutablePointer<CachedGlyph>
        let capacity: Int

        init?(capacity: Int, allocate: (Int, Int) -> UnsafeMutableRawPointer?) {
            let stride = MemoryLayout<UInt64>.stride + MemoryLayout<CachedGlyph>.stride
            guard capacity <= Int.max / stride, let bytes = allocate(capacity, stride) else { return nil }
            self.capacity = capacity
            keys = bytes.bindMemory(to: UInt64.self, capacity: capacity)
            values = (bytes + capacity * MemoryLayout<UInt64>.stride).bindMemory(to: CachedGlyph.self, capacity: capacity)
        }

        deinit { free(keys) }

        func slot(_ identity: UInt64) -> Int {
            let mixed = identity &* 0x9e37_79b9_7f4a_7c15
            var index = Int(mixed >> (64 - capacity.trailingZeroBitCount))
            while keys[index] != 0 && keys[index] != identity { index = (index + 1) & (capacity - 1) }
            return index
        }

        func insert(_ identity: UInt64, _ glyph: CachedGlyph) {
            let index = slot(identity)
            values.advanced(by: index).initialize(to: glyph)
            keys[index] = identity
        }
    }

    private var buckets: Buckets?
    private(set) var used = 0
    var capacity: Int { buckets?.capacity ?? 0 }

    func find(_ key: RenderGlyphKey) -> UnsafePointer<CachedGlyph>? {
        guard let buckets else { return nil }
        let index = buckets.slot(key.identity)
        return buckets.keys[index] == 0 ? nil : UnsafePointer(buckets.values + index)
    }

    func reserve(_ additional: Int = 1, allocate: (Int, Int) -> UnsafeMutableRawPointer? = { calloc($0, $1) }) -> Bool {
        let (needed, overflow) = used.addingReportingOverflow(additional)
        guard additional >= 0, !overflow else { return false }
        if needed <= capacity * 4 / 5 { return true }
        var next = max(256, capacity)
        // Every allocated bucket contains more than five bytes, so next * 4 also fits.
        while needed > next * 4 / 5 {
            guard next <= Int.max / 8 else { return false }
            next *= 2
        }
        guard let replacement = Buckets(capacity: next, allocate: allocate) else { return false }
        if let previous = buckets {
            for i in 0..<previous.capacity where previous.keys[i] != 0 {
                replacement.insert(previous.keys[i], previous.values[i])
            }
        }
        buckets = replacement
        return true
    }

    /// The caller reserves capacity before rasterizing under the exclusive grid lock.
    func publish(_ key: RenderGlyphKey, _ glyph: CachedGlyph) {
        buckets!.insert(key.identity, glyph)
        used += 1
    }
}
