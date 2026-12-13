// Width growth unwraps before growing the viewport. When narrowing, height
// changes first; its detached source pages must survive until the rewrite commits.
nonisolated struct HeightCheckpoint {
    var prefix = ScreenPageChain()
    var suffix = ScreenPageChain()
    var partial: PageChain.Page?
    var partial_rows: UInt16 = 0
    var partial_serial: UInt64 = 0
}

nonisolated extension PageGridResize {
    var state: UnsafeMutablePointer<ScreenGridStorage> { history.grid }
    var chain: PageChain.Chain { state.pointer(to: \.pages)! }
    var pins: UnsafePointer<TrackedPinStorage> { UnsafePointer(state.pointer(to: \.tracked_pins)!) }
    private var total: UnsafeMutablePointer<Int> { state.pointer(to: \.total_rows)! }
    var dimensions: Int { history.dimensions }
    private var activeTop: Int { total.pointee - Int(state.pointee.rows) }
    var pages: HistoryPageChain { .init(context: history.storage) }

    func growthState() -> HistoryTail { history.growth }

    func clearHistory() { history.clearHistory() }

    func apply() -> Bool {
        precondition(width > 0 && rows > 0)
        let oldCache = state.pointee.viewport_pin_row_offset, oldScan = state.pointee.page_compression, oldLimits = state.pointee.limits
        let oldViewport = history.growth.viewportMode
        state.pointee.viewport_pin_row_offset = .init()
        state.pointee.page_compression = .init()
        state.pointee.page_compression.activity_serial = oldScan.activity_serial
        HistoryRowCount.mark(&state.pointee.page_compression.activity_serial)
        let capacity = HistoryPageChain.standardCapacity(width: width).rows
        state.pointee.limits.lines.min = Int(capacity)
        state.pointee.limits.bytes.min = minimumHistoryBytes(history.storage.layout.pool_bytes, capacity, rows)
        let narrowing = reflow && width < state.pointee.cols && rows != state.pointee.rows
        let success = narrowing ? resizeWithCheckpoint(growing: rows > state.pointee.rows) : resize(checkpoint: nil)
        guard success else {
            state.pointee.viewport_pin_row_offset = oldCache
            state.pointee.page_compression = oldScan
            state.pointee.limits = oldLimits
            history.growth.viewportMode = oldViewport
            return false
        }
        if reflow, history.growth.viewportMode == .pin {
            let top = PagePosition.locate(edge: chain.pointee.last!, distance: UInt(state.pointee.rows), fromEnd: true, dimensions: dimensions)!
            if top.rowDistance(to: history.growth.viewport.pointee, dimensions: dimensions) >= 0 { history.growth.viewportMode = .active }
        }
        let historyRows = total.pointee - Int(state.pointee.rows)
        let bound = state.pointee.limits.lines
        let maximum = max(UInt(bitPattern: bound.explicit_limit), UInt(bitPattern: bound.min))
        if historyRows > 0, UInt(historyRows) > maximum {
            let live = growthState()
            let removed = pages.trim(live.edges, maximum: maximum, byBytes: false)
            if removed > 0 {
                live.count.mark()
                live.fixViewport(afterRemoving: removed)
            }
        }
        return true
    }

    func rectangular(width: UInt16, cursorY: UInt16, checkpoint: UnsafeMutablePointer<HeightCheckpoint>? = nil) -> Bool {
        var live = growthState()
        let pull = pull_scrollback && (!has_cursor || cursorY >= state.pointee.rows - 1)
        return withUnsafeMutablePointer(to: &live) { growth in
            withUnsafePointer(to: history.storage) { storage in
                if let checkpoint { growth.pointee.edges.prefix = checkpoint.pointer(to: \.prefix) }
                let fixed = RectangularResizeStorage(growth: growth, storage: storage, allocator: allocator.assumingMemoryBound(to: HistoryBlockAllocator.self).pointee,
                                                     columns: state.pointer(to: \.cols)!, active_height: state.pointer(to: \.rows)!, checkpoint: checkpoint)
                return fixed.resize(width: width, height: rows, pullHistory: pull)
            }
        }
    }

    private func resize(checkpoint: UnsafeMutablePointer<HeightCheckpoint>?) -> Bool {
        let old = state.pointee.cols
        guard reflow, old != width else { return rectangular(width: width, cursorY: cursor_y) }
        if width > old {
            return reflowColumns(cursorY: cursor_y) && rectangular(width: width, cursorY: cursor_y)
        }
        let absolute = has_cursor ? activeTop + Int(cursor_y) : nil
        guard rectangular(width: old, cursorY: cursor_y, checkpoint: checkpoint) else { return false }
        let adjusted = absolute.flatMap { $0 >= activeTop ? UInt16($0 - activeTop) : nil } ?? cursor_y
        return reflowColumns(cursorY: adjusted)
    }

    private func resizeWithCheckpoint(growing: Bool) -> Bool {
        withSavedCoordinates { resizeHeight(growing: growing, coordinates: $0) }
    }

    func withSavedCoordinates(_ body: (UnsafeMutablePointer<ReflowCoordinate>) -> Bool) -> Bool {
        let count = pins.pointee.count
        let stride = MemoryLayout<ReflowCoordinate>.stride
        if count <= 512 / stride {
            return withUnsafeTemporaryAllocation(of: ReflowCoordinate.self, capacity: count) { coordinates in
                body(coordinates.baseAddress!)
            }
        }
        let (size, overflow) = count.multipliedReportingOverflow(by: stride)
        guard !overflow, let buffer = ScreenMemory(allocator).allocate(size) else { return false }
        defer { ScreenMemory(allocator).release(buffer, size) }
        return body(buffer.bindMemory(to: ReflowCoordinate.self, capacity: count))
    }

    private func resizeHeight(growing: Bool, coordinates: UnsafeMutablePointer<ReflowCoordinate>) -> Bool {
        let saved = ReflowPins(store: pins, buffer: coordinates)
        let original = chain.pointee
        let last = original.last!
        let oldLastRows = UInt16(PageDimensions(last, offset: dimensions).rows)
        let oldHeight = state.pointee.rows
        let oldTotal = total.pointee
        let oldBytes = state.pointee.page_size
        let oldSerial = state.pointee.page_serial
        let oldViewport = state.pointee.viewport
        var edits = HeightCheckpoint()
        if resize(checkpoint: &edits) {
            release(edits.prefix.first)
            release(edits.suffix.first)
            return true
        }

        let current = chain.pointee
        if growing {
            let extra = last.pointee.next
            last.pointee.next = nil
            restoreRows(last, oldLastRows)
            release(extra)
        }
        if let tail = edits.prefix.last {
            tail.pointee.next = current.first
            current.first!.pointee.prev = tail
        }
        if let head = edits.suffix.first {
            current.last!.pointee.next = head
            head.pointee.prev = current.last
        }
        if let partial = edits.partial {
            restoreRows(partial, edits.partial_rows)
            partial.pointee.serial = edits.partial_serial
        }
        chain.pointee = original
        state.pointee.rows = oldHeight
        total.pointee = oldTotal
        state.pointee.page_size = oldBytes
        state.pointee.page_serial = oldSerial
        state.pointee.viewport = oldViewport
        saved.restore()
        return false
    }

    private func restoreRows(_ node: PageChain.Page, _ rows: UInt16) {
        UnsafeMutableRawPointer(node).storeBytes(of: rows, toByteOffset: dimensions + MemoryLayout<UInt16>.stride, as: UInt16.self)
    }

    private func release(_ first: PageChain.Page?) {
        var current = first
        while let page = current {
            current = page.pointee.next
            pages.release(page, mode: .release, total: nil)
        }
    }
}
