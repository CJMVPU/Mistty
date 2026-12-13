// The grid publishes its viewport and optional screen cursor only after the
// pools, page chain and pin slab have all been acquired.
nonisolated extension ScreenGridLifetime {
    private var pages: HistoryPageChain { HistoryPageChain(context: storage) }

    func create(_ options: ScreenGridOptions, cursor: UnsafeMutablePointer<PinSlot?>?) -> Bool {
        grid.pointee = .init()
        grid.pointee.cols = options.cols
        grid.pointee.rows = options.rows
        grid.pointee.total_rows = Int(options.rows)
        let capacity = HistoryPageChain.standardCapacity(width: options.cols)
        grid.pointee.limits.lines = .init(explicit_limit: options.max_lines, min: Int(capacity.rows))
        grid.pointee.limits.bytes = .init(explicit_limit: options.max_bytes, min: minimumHistoryBytes(storage.layout.pool_bytes, capacity.rows, options.rows))
        guard ScreenAllocationProbe.grid(0), HistoryPageLifetime(pools: storage.pools).initialize(nodes: 1, buffers: 4) else { return false }
        var committed = false
        defer { if !committed { destroy() } }
        guard ScreenAllocationProbe.grid(1), blank(capacity), ScreenAllocationProbe.grid(2) else { return false }
        func pin() -> PinSlot? {
            guard let slot = TrackedPins.create(&grid.pointee.tracked_pins, UnsafeMutableRawPointer(mutating: allocator)) else { return nil }
            slot.pointee.setPosition(.init(node: grid.pointee.pages.first!, y: 0, x: 0, garbage: false))
            return slot
        }
        guard let top = pin() else { return false }
        var active: PinSlot?
        if cursor != nil {
            guard let slot = pin() else { return false }
            active = slot
        }
        guard ScreenAllocationProbe.grid(3) else { return false }
        grid.pointee.viewport_pin = top
        cursor?.pointee = active
        committed = true
        return true
    }

    func destroy() {
        TrackedPins.destroy(&grid.pointee.tracked_pins, UnsafeMutableRawPointer(mutating: allocator))
        pages.release(&grid.pointee.pages)
        HistoryPageLifetime(pools: storage.pools).close()
    }

    private func blank(_ capacity: HistoryCapacity) -> Bool {
        pages.blank(&grid.pointee.pages, layout: ScreenPageHeader.layout(capacity), rows: grid.pointee.rows, serial: &grid.pointee.page_serial, bytes: &grid.pointee.page_size)
    }

    func reset() {
        let activity = grid.pointee.page_compression.activity_serial
        grid.pointee.page_compression = .init()
        grid.pointee.page_compression.activity_serial = activity
        grid.pointee.page_serial_epoch = grid.pointee.page_serial
        let capacity = HistoryPageChain.standardCapacity(width: grid.pointee.cols)
        let rebuilt = blank(capacity)
        precondition(rebuilt, "A live grid must retain enough pages for its viewport")
        grid.pointee.total_rows = Int(grid.pointee.rows)
        TrackedPins.reset(&grid.pointee.tracked_pins, UnsafeMutableRawPointer(grid.pointee.pages.first!), grid.pointee.viewport_pin!)
        grid.pointee.viewport = 0
    }
}

nonisolated extension ScreenGridLifetime {
    // Failure leaves the provisional pin registry available to its caller until
    // the external remap table has been unwound, then destroy releases it all.
    func clone(_ options: HistoryClone, from top: PagePosition, through bottom: PagePosition?) -> UInt8 {
        grid.pointee = .init()
        grid.pointee.cols = options.source.pointee.cols
        grid.pointee.rows = options.source.pointee.rows
        grid.pointee.limits = options.source.pointee.limits
        let buffers = cloneHistoryPageCount(top.node!, bottom?.node)
        guard HistoryPageLifetime(pools: storage.pools).initialize(nodes: 1, buffers: buffers),
              let viewport = TrackedPins.create(&grid.pointee.tracked_pins, UnsafeMutableRawPointer(mutating: allocator)) else { return 9 }
        grid.pointee.viewport_pin = viewport
        let clone = HistoryGridClone(grid: grid, source: options, allocator: UnsafeMutableRawPointer(mutating: allocator))
        let capacity = HistoryPageChain.standardCapacity(width: grid.pointee.cols)
        return HistoryPageChain(context: storage).clone(clone, from: top, through: bottom,
                                                             standard: capacity)
    }

    private func cloneHistoryPageCount(_ top: PageChain.Page, _ bottom: PageChain.Page?) -> Int {
        guard let bottom else { return 0 }
        var node = top, count = 1
        while node != bottom {
            guard let next = node.pointee.next else { return 0 }
            node = next
            count += 1
        }
        return count
    }
}
