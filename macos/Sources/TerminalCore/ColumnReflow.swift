import Darwin

// The screen lock excludes readers throughout reflow. The writer can use the
// actual pin slots and destination chain, while the original pages and slot
// addresses remain available for allocation-free rollback.
nonisolated extension PageGridResize {
    func reflowColumns(cursorY: UInt16) -> Bool {
        let anchors = ReflowAnchorGrid(grid: self, rows: state.pointee.rows, columns: state.pointee.cols, y: cursorY)
        guard let pinned = anchors.capture() else { return false }
        defer { anchors.release(pinned) }
        return withSavedCoordinates { buffer in
            rewrite(anchors: anchors, pinned: pinned, coordinates: buffer)
        }
    }

    private func rewrite(anchors: ReflowAnchorGrid, pinned: ReflowAnchors, coordinates: UnsafeMutablePointer<ReflowCoordinate>) -> Bool {
        let edges = history.growth.edges, serial = history.growth.serial
        let source = chain.pointee
        let originalBytes = edges.bytes.pointee, originalRows = edges.total.pointee
        let originalWidth = state.pointee.cols, originalSerial = serial.pointee
        let head = pages.header(source.first!).pointee
        var capacity = head.capacity
        if !PageStoreLayout.adjust(&capacity, columns: width) {
            capacity.cols = width
            capacity.rows = min(head.size.rows, capacity.rows)
        }

        // Only staged pages count against the budget while their source chain is borrowed.
        edges.bytes.pointee = 0
        guard let first = pages.acquire(ScreenPageHeader.layout(capacity), exact: false, serial: &serial.pointee, total: edges.bytes) else {
            edges.bytes.pointee = originalBytes
            return false
        }
        pages.header(first).pointee.size.rows = 1
        let saved = ReflowPins(store: pins, buffer: coordinates)
        _ = PageChain.reset(chain, to: first)
        state.pointee.cols = width
        let storage = history.storage
        let residency = HistoryCompression(pools: storage.pools, allocator: allocator.assumingMemoryBound(to: HistoryBlockAllocator.self).pointee,
                                           layout: storage.layout, simulate_reclaim: !storage.advise, allow_discard: allow_discard)
        let journal = ColumnReflowJournal.open(source, bytes: originalBytes, context: residency)
        var current = source.first
        var writer = ReflowWriter(node: first, header: pages.header(first))
        while let page = current {
            guard writeSource(page, writer: &writer, pin: pinned.cursor) else { break }
            journal?.reclaim(page, staged: edges.bytes.pointee, context: residency)
            current = page.pointee.next
        }
        journal?.finish()
        if current == nil {
            edges.total.pointee = writer.total
            let growHeight = width > originalWidth && rows > state.pointee.rows
            if anchors.restore(pinned), !growHeight || rectangular(width: width, cursorY: cursor_y) {
                var old = source
                pages.release(&old)
                return true
            }
        }

        var discarded = chain.pointee
        chain.pointee = source
        state.pointee.cols = originalWidth
        edges.bytes.pointee = originalBytes
        edges.total.pointee = originalRows
        serial.pointee = originalSerial
        saved.restore()
        pages.release(&discarded)
        let restored = journal?.restore() ?? 0
        metrics?.pointee.rollback_compressions += restored
        return false
    }

    private func writeSource(_ source: PageChain.Page, writer: inout ReflowWriter, pin: PinSlot?) -> Bool {
        func write() -> Bool {
            withUnsafePointer(to: self) { writer.write(source: source, grid: $0, cursor: pin) }
        }
        let slot = pages.cold(source), block = slot.pointee
        guard let encoded = block.encoded else { return write() }
        // Borrow the original virtual address without consuming its compressed backing.
        let raw = pages.header(source).pointee.memory, storage = history.storage
        if storage.advise {
            let status = ScreenPageMemory.reuse(raw.memory, bytes: raw.length)
            if status != 0 { HistoryPageResidency.report(status, reuse: true) }
        }
        let decoded = decodeHistoryLZ4(encoded, block.length, raw.memory, raw.length)
        precondition(decoded == 0, "Invalid compressed reflow source")
        slot.pointee = .init()
        defer {
            if storage.advise {
                let status = ScreenPageMemory.discard(raw.memory, bytes: raw.length, dirty: raw.length, clear: false)
                if status != 0 { HistoryPageResidency.report(status, reuse: false) }
            } else { memset(raw.memory, 0, raw.length) }
            slot.pointee = block
        }
        return write()
    }
}

nonisolated struct ReflowCoordinate {
    let slot: PinSlot
    let node: UnsafeMutableRawPointer?
    let y: UInt16
    let x: UInt16
    let garbage: Bool
}

// A nested resize may grow the dense index while adding a temporary pin.
// Slots retain their addresses; save those along with the original positions.
nonisolated struct ReflowPins {
    let coordinates: UnsafeBufferPointer<ReflowCoordinate>

    init(store: UnsafePointer<TrackedPinStorage>, buffer: UnsafeMutablePointer<ReflowCoordinate>) {
        let slots = UnsafeBufferPointer(start: store.pointee.items, count: store.pointee.count)
        for (index, slot) in slots.enumerated() {
            let slot = slot!
            let pin = slot.pointee
            buffer[index] = .init(slot: slot, node: pin.node, y: pin.y, x: pin.x, garbage: pin.garbage)
        }
        coordinates = .init(start: buffer, count: slots.count)
    }

    func restore() {
        for coordinate in coordinates {
            let pin = coordinate.slot
            pin.pointee.node = coordinate.node
            pin.pointee.y = coordinate.y
            pin.pointee.x = coordinate.x
            pin.pointee.garbage = coordinate.garbage
        }
    }
}
