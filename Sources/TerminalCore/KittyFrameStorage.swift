import Darwin

// The image lends its allocator for each operation. A failed resize leaves
// the original descriptors and every pixel allocation owned by this table.
nonisolated extension KittyFrameTable {
    mutating func reserve(_ minimum: Int, exact: Bool, allocator: KittyImageAllocator) -> Bool {
        guard minimum >= 0 && minimum < Int(UInt32.max) else { return false }
        if minimum <= capacity { return true }
        let requested = exact ? minimum : minimum + minimum / 2 + max(1, 128 / MemoryLayout<KittyStoredFrame>.stride)
        guard let buffer = allocator.resizeFrames(entries, requested: requested) else { return false }
        entries = buffer
        capacity = requested
        return true
    }

    mutating func append(_ frame: KittyStoredFrame) {
        precondition(count < capacity)
        entries[count] = frame
        count += 1
        pixel_bytes += frame.byte_count
    }

    // Deleting frame 1 transfers the first extra frame to the root. A pending
    // root contributes reserved bytes even though it has no pixels to free.
    mutating func remove(_ number: UInt32, root: inout KittyStoredFrame,
                         playback: inout KittyPlayback,
                         allocator: KittyImageAllocator) -> KittyFrameChange {
        let index = number == 1 ? 0 : Int(number - 2)
        let frame = entries[index]
        let discarded = number == 1 ? root : frame
        if let pixels = discarded.pixels, discarded.byte_count > 0 { allocator.releasePixels(pixels, discarded.byte_count) }
        if number == 1 { root = frame }
        count -= 1
        pixel_bytes -= frame.byte_count
        if count > index {
            memmove(entries + index, entries + index + 1, (count - index) * MemoryLayout<KittyStoredFrame>.stride)
        }
        let changed = playback.removed(number: number, remaining: UInt32(count), promotedGap: frame.gap_ms)
        return .init(released_bytes: discarded.byte_count, changed: changed)
    }

    mutating func release(allocator: KittyImageAllocator) {
        for frame in UnsafeBufferPointer(start: entries, count: count) where frame.byte_count > 0 {
            allocator.releasePixels(frame.pixels, frame.byte_count)
        }
        if capacity > 0 { allocator.release(entries, capacity * MemoryLayout<KittyStoredFrame>.stride) }
        self = .init()
    }
}
