import Darwin

// Production storage has no borrowed allocator. Core tests keep a copy of
// the fixture allocator so a link can outlive its original cursor location.
nonisolated struct ScreenMemory {
    init(_ context: UnsafeRawPointer? = nil) {}
    init(owner: HistoryBlockAllocator) {}
    init(cursor: UnsafeRawPointer) {}

    func allocate(_ bytes: Int, alignment: Int = 8) -> UnsafeMutableRawPointer? {
        guard bytes > 0 else { return nil }
        if alignment <= 8 { return malloc(bytes) }
        var pointer: UnsafeMutableRawPointer?
        return posix_memalign(&pointer, alignment, bytes) == 0 ? pointer : nil
    }

    func release(_ pointer: UnsafeMutableRawPointer, _ bytes: Int, alignment: Int = 8) {
        free(pointer)
    }
}

typealias PinSlot = UnsafeMutablePointer<TrackedPinSlot>
typealias PinStore = UnsafeMutablePointer<TrackedPinStorage>

// The active index is movable; coordinates handed to a viewport, selection,
// search result or image must retain their addresses even as the index grows.
private nonisolated struct PinSlab {
    let previous: UnsafeMutableRawPointer?
    let capacity: Int
    var used: Int

    static func bytes(for capacity: Int) -> Int {
        MemoryLayout<Self>.stride + capacity * MemoryLayout<TrackedPinSlot>.stride
    }

    static func slots(_ base: UnsafeMutableRawPointer) -> PinSlot {
        (base + MemoryLayout<Self>.stride).assumingMemoryBound(to: TrackedPinSlot.self)
    }

    static func grow(_ store: PinStore, _ memory: ScreenMemory) -> Bool {
        let old = store.pointee
        // Every screen tracks a viewport and cursor. Grow by half thereafter
        // to limit unused pin slots and index entries in large selections.
        let additional = max(2, old.capacity / 2)
        guard additional <= (Int.max - MemoryLayout<Self>.stride) / MemoryLayout<TrackedPinSlot>.stride,
              old.capacity <= Int.max / MemoryLayout<PinSlot?>.stride - additional else { return false }
        let capacity = old.capacity + additional
        let size = bytes(for: additional)
        guard let slab = memory.allocate(size) else { return false }
        guard let index = memory.allocate(capacity * MemoryLayout<PinSlot?>.stride) else {
            memory.release(slab, size)
            return false
        }
        slab.bindMemory(to: Self.self, capacity: 1).initialize(to: Self(previous: old.slabs, capacity: additional, used: 0))
        (slab + MemoryLayout<Self>.stride).bindMemory(to: TrackedPinSlot.self, capacity: additional)
        let items = index.bindMemory(to: PinSlot?.self, capacity: capacity)
        if let previous = old.items {
            items.moveInitialize(from: previous, count: old.count)
            memory.release(previous, old.capacity * MemoryLayout<PinSlot?>.stride)
        }
        store.pointee.slabs = slab
        store.pointee.items = items
        store.pointee.capacity = capacity
        return true
    }

    // A caller may untrack a foreign or already-released address. Compare
    // addresses before reading an index, including for large search results.
    static func activeIndex(_ store: TrackedPinStorage, _ pin: PinSlot) -> Int? {
        guard let items = store.items else { return nil }
        if store.count <= 8 {
            for index in 0..<store.count where items[index] == pin { return index }
            return nil
        }
        let address = UInt(bitPattern: pin)
        let stride = UInt(MemoryLayout<TrackedPinSlot>.stride)
        var base = store.slabs
        while let slab = base {
            let header = slab.assumingMemoryBound(to: Self.self).pointee
            let start = UInt(bitPattern: slots(slab))
            if address >= start {
                let delta = address - start
                if delta < UInt(header.used) * stride && delta % stride == 0 {
                    let index = pin.pointee.index
                    if index >= 0 && index < store.count && items[index] == pin { return index }
                    return nil
                }
            }
            base = header.previous
        }
        return nil
    }
}

nonisolated enum TrackedPins {
    static func create(_ store: PinStore, _ context: UnsafeRawPointer) -> PinSlot? {
        if store.pointee.count == store.pointee.capacity && !PinSlab.grow(store, .init(context)) { return nil }
        let slot: PinSlot
        if let available = store.pointee.available {
            slot = available
            store.pointee.available = slot.pointee.node?.assumingMemoryBound(to: TrackedPinSlot.self)
        } else {
            let base = store.pointee.slabs!
            let slab = base.assumingMemoryBound(to: PinSlab.self)
            slot = PinSlab.slots(base) + slab.pointee.used
            slab.pointee.used += 1
            slot.initialize(to: TrackedPinSlot())
        }
        let index = store.pointee.count
        slot.pointee.index = index
        (store.pointee.items! + index).initialize(to: slot)
        store.pointee.count += 1
        return slot
    }

    static func contains(
        _ store: UnsafePointer<TrackedPinStorage>, _ pin: PinSlot
    ) -> Bool {
        PinSlab.activeIndex(store.pointee, pin) != nil
    }

    static func release(
        _ store: PinStore, _ pin: PinSlot
    ) {
        guard let index = PinSlab.activeIndex(store.pointee, pin) else { return }
        release(store, pin, at: index)
    }

    /// A placement already owns a readable slot in this screen's registry.
    /// Check its current index against the dense registry before changing it.
    static func releaseOwned(_ store: PinStore, _ pin: PinSlot) {
        let index = pin.pointee.index
        guard index >= 0, index < store.pointee.count, store.pointee.items[index] == pin else { return }
        release(store, pin, at: index)
    }

    private static func release(_ store: PinStore, _ pin: PinSlot, at index: Int) {
        let items = store.pointee.items!
        let last = store.pointee.count - 1
        let moved = (items + last).move()!
        if last != index {
            items[index] = moved
            moved.pointee.index = index
        }
        store.pointee.count = last
        pin.pointee.index = -1
        pin.pointee.node = store.pointee.available.map(UnsafeMutableRawPointer.init)
        store.pointee.available = pin
    }

    static func reset(
        _ store: UnsafePointer<TrackedPinStorage>, _ node: UnsafeMutableRawPointer,
        _ viewport: PinSlot
    ) {
        let state = store.pointee
        for index in 0..<state.count {
            let pin = state.items![index]!
            pin.pointee.node = node
            pin.pointee.x = 0
            pin.pointee.y = 0
            pin.pointee.garbage = pin != viewport
        }
    }

    static func destroy(_ store: PinStore, _ context: UnsafeRawPointer) {
        let memory = ScreenMemory(context)
        let state = store.pointee
        var base = state.slabs
        while let slab = base {
            let header = slab.assumingMemoryBound(to: PinSlab.self).move()
            base = header.previous
            PinSlab.slots(slab).deinitialize(count: header.used)
            memory.release(slab, PinSlab.bytes(for: header.capacity))
        }
        if let items = state.items {
            items.deinitialize(count: state.count)
            memory.release(items, state.capacity * MemoryLayout<PinSlot?>.stride)
        }
        store.pointee = TrackedPinStorage()
    }
}
