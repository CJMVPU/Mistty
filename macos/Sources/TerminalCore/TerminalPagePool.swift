// Every checkout reserves a free-list slot before publishing the item.
// Page mappings keep their VM tag. Bookkeeping and ordinary nodes use Swift's
// heap path, and the pool retains no pointers into the enclosing screen.
private nonisolated struct TerminalPagePool {
    typealias Item = UnsafeMutableRawPointer
    let vmTag: UInt8
    var slots: UnsafeMutablePointer<Item>?
    var capacity = 0
    var available = 0
    var live = 0

    func allocateItem(_ pool: HistoryPoolBinding) -> Item? {
        pool.allocateItem(bytes: pool.item_size, vmTag: vmTag)
    }

    func freeItem(_ item: Item, pool: HistoryPoolBinding) {
        pool.releaseItem(item, bytes: pool.item_size, vmTag: vmTag)
    }

    // A checked-out buffer always has a reserved slot. Returning one is
    // infallible and never dirties its demand-paged memory.
    mutating func reserve(_ count: Int, pool: HistoryPoolBinding) -> Bool {
        guard count > capacity else { return true }
        precondition(available == 0)
        let (bytes, overflow) = count.multipliedReportingOverflow(by: MemoryLayout<Item>.stride)
        guard !overflow, let buffer = pool.memory(item: false).allocate(bytes) else { return false }
        if let slots { pool.memory(item: false).release(slots, capacity * MemoryLayout<Item>.stride) }
        slots = buffer.bindMemory(to: Item.self, capacity: count)
        capacity = count
        return true
    }

    mutating func checkout(pool: HistoryPoolBinding) -> Item? {
        if available > 0 {
            available -= 1
            return (slots! + available).move()
        }
        if live == capacity {
            let (next, overflow) = live.addingReportingOverflow(max(8, live / 2))
            guard !overflow, reserve(next, pool: pool) else { return nil }
        }
        guard let item = allocateItem(pool) else { return nil }
        live += 1
        return item
    }

    mutating func recycle(_ item: Item) {
        precondition(available < live)
        (slots! + available).initialize(to: item)
        available += 1
    }

    mutating func trim(keeping keep: Int, pool: HistoryPoolBinding) {
        // Checked-out mappings can survive a screen reset. Only idle items are releasable.
        while available > 0 && live > keep {
            available -= 1
            freeItem((slots! + available).move(), pool: pool)
            live -= 1
        }
    }
}

nonisolated extension HistoryPoolBinding {
    fileprivate func memory(item: Bool) -> ScreenMemory { .init() }

    private var pool: UnsafeMutablePointer<TerminalPagePool> {
        owner.pointee!.assumingMemoryBound(to: TerminalPagePool.self)
    }

    func allocateItem(bytes: Int, vmTag: UInt8) -> UnsafeMutableRawPointer? {
        if vmTag != 0 { return ScreenPageMemory.map(bytes: bytes, alignment: ScreenPageMemory.pageSize, tag: vmTag) }
        return memory(item: true).allocate(bytes, alignment: item_alignment)
    }

    func releaseItem(_ item: UnsafeMutableRawPointer, bytes: Int, vmTag: UInt8) {
        if vmTag != 0 {
            ScreenPageMemory.unmap(item, bytes: bytes)
        } else {
            memory(item: true).release(item, bytes, alignment: item_alignment)
        }
    }

    func start(count: Int, vmTag: UInt8) -> Bool {
        typealias Pool = TerminalPagePool
        guard owner.pointee == nil, count >= 0, count <= Int.max / MemoryLayout<Pool.Item>.stride,
              let storage = memory(item: false).allocate(MemoryLayout<Pool>.stride) else { return false }
        let state = storage.bindMemory(to: Pool.self, capacity: 1)
        state.initialize(to: Pool(vmTag: vmTag))
        owner.pointee = storage
        guard state.pointee.reserve(count, pool: self) else { close(); return false }
        for _ in 0..<count {
            guard let item = state.pointee.allocateItem(self) else { close(); return false }
            state.pointee.live += 1
            state.pointee.recycle(item)
        }
        return true
    }

    func checkout(vmTag: UInt8) -> UnsafeMutableRawPointer? {
        if owner.pointee == nil, !start(count: 0, vmTag: vmTag) { return nil }
        return pool.pointee.checkout(pool: self)
    }

    func recycle(_ item: UnsafeMutableRawPointer) { pool.pointee.recycle(item) }

    func discard(_ item: UnsafeMutableRawPointer) {
        let state = pool
        precondition(state.pointee.available < state.pointee.live)
        state.pointee.freeItem(item, pool: self)
        state.pointee.live -= 1
    }

    func trim(keeping count: Int) {
        if owner.pointee != nil { pool.pointee.trim(keeping: count, pool: self) }
    }

    func close() {
        guard let storage = owner.pointee else { return }
        let state = pool
        precondition(state.pointee.available == state.pointee.live)
        state.pointee.trim(keeping: 0, pool: self)
        let contents = state.move()
        let heap = memory(item: false)
        if let slots = contents.slots {
            heap.release(slots, contents.capacity * MemoryLayout<TerminalPagePool.Item>.stride)
        }
        heap.release(storage, MemoryLayout<TerminalPagePool>.stride)
        owner.pointee = nil
    }
}
