nonisolated extension UnsafeMutablePointer where Pointee == ScreenGridStorage {
    func edges(mode: HistoryPageLifetime.ReturnMode) -> HistoryEdges {
        HistoryEdges(chain: pointer(to: \.pages)!, prefix: nil, pins: UnsafePointer(pointer(to: \.tracked_pins)!),
                     bytes: pointer(to: \.page_size)!, total: pointer(to: \.total_rows)!,
                     activeRows: pointee.rows, returnMode: mode)
    }

    var rowCount: HistoryRowCount {
        let lines = pointee.limits.lines
        return .init(total: pointer(to: \.total_rows)!, activity: pointer(to: \.page_compression.activity_serial)!,
                     limit: Int(bitPattern: max(UInt(bitPattern: lines.explicit_limit), UInt(bitPattern: lines.min))))
    }

    func growth(dimensions: Int, mode: HistoryPageLifetime.ReturnMode) -> HistoryTail {
        let edges = edges(mode: mode)
        let limits = pointee.limits
        let viewport = UnsafeMutableRawPointer(pointee.viewport_pin!).assumingMemoryBound(to: PagePosition.self)
        return HistoryTail(edges: edges, viewport: viewport, modeStorage: pointer(to: \.viewport)!,
                           viewportOffset: pointee.viewport_pin_row_offset.valid ? pointer(to: \.viewport_pin_row_offset.value) : nil,
                           serial: pointer(to: \.page_serial)!, count: rowCount,
                           byteLimit: Int(bitPattern: max(UInt(bitPattern: limits.bytes.explicit_limit), UInt(bitPattern: limits.bytes.min))),
                           dimensions: dimensions, appended: nil)
    }
}

// Row headers reference their cells by offset, so rows within one page can
// move without relocating the associated graphemes, links or styles.
nonisolated extension HistoryRowEdit {
    private var pages: HistoryPageChain { .init(context: storage) }
    var dimensions: Int { storage.dimensions }
    var growth: HistoryTail { grid.growth(dimensions: dimensions, mode: .reclaim) }
    private var edges: HistoryEdges { grid.edges(mode: .reclaim) }

    private func borrow(_ node: PageChain.Page) -> HistoryPageView {
        HistoryPageView(borrowing: pages.resident(node))
    }

    private func invalidate(_ node: PageChain.Page) {
        node.pointee.serial = grid.pointee.page_serial
        grid.pointee.page_serial += 1
    }

    private func reset(_ page: HistoryPageView, row: Int) {
        var blank = page.range
        blank.whole_rows = true
        _ = ScreenRowErase(range: blank, memory: page.memory).run(rows: page.headers + row)
    }

    func adjust(_ node: PageChain.Page, dimension: HistoryPageEdit.Dimension) -> (HistoryPageEdit.Outcome, PageChain.Page?) {
        var edit = HistoryEditDescriptor(grid: grid, source: node, storage: storage, result: nil, maximum_page_bytes: maximum_page_bytes)
        let outcome = withUnsafeMutablePointer(to: &edit) { HistoryPageEdit(edit: $0).adjust(dimension) }
        return (outcome, edit.result)
    }

    // Growth replaces a destination node and remaps its tracked pins.
    // Keep the source resident while retrying against the new mapping.
    private func copyBoundary(from next: HistoryPageView, to node: PageChain.Page, destination: HistoryPageView) {
        var target = node
        var page = destination
        while true {
            do {
                try page.rowCopier(from: next).copy(sourceRow: next.headers, to: page.headers + Int(page.rows.pointee) - 1)
                return
            } catch {
                let (outcome, replacement) = adjust(target, dimension: error.capacityDimension)
                // A preceding row has already moved. Exhaustion here is unrecoverable.
                precondition(outcome == .committed, "Cannot grow the destination of a partially shifted row")
                target = replacement!
                page = borrow(target)
            }
        }
    }

    private func crossPagePins(on node: PageChain.Page, last: UInt16, dimensions: Int) {
        let previous = node.pointee.prev!
        let tail = UInt16(PageDimensions(previous, offset: dimensions).rows - 1)
        let store = edges.pins.pointee
        for index in 0..<store.count {
            let pin = store.items[index]!
            guard pin.pointee.node == UnsafeMutableRawPointer(node), pin.pointee.y <= last else { continue }
            if pin.pointee.y == 0 {
                pin.pointee.node = UnsafeMutableRawPointer(previous)
                pin.pointee.y = tail
            } else { pin.pointee.y -= 1 }
        }
    }

    func shift(from first: PagePosition, following: UInt?) {
        HistoryRowCount.mark(&grid.pointee.page_compression.activity_serial)
        let anchor = UnsafeMutableRawPointer(grid.pointee.viewport_pin!).assumingMemoryBound(to: PagePosition.self)
        var viewport = ScreenViewport(chain: grid.pointee.pages, anchor: anchor, reader: nil, dimensions: dimensions,
                                      total: grid.pointee.total_rows, height: Int(grid.pointee.rows), offset: grid.pointee.viewport_pin_row_offset.value,
                                      mode: grid.pointee.viewport, cached: grid.pointee.viewport_pin_row_offset.valid)
        shift(from: first.node!, row: first.y, following: following, viewport: &viewport)
        grid.pointee.viewport = viewport.mode
        grid.pointee.viewport_pin_row_offset = .init(value: viewport.cached ? viewport.offset : 0, valid: viewport.cached)
    }

    private func shift(from first: PageChain.Page, row: UInt16, following: UInt?, viewport: inout ScreenViewport) {
        var node = first
        var page = borrow(node)
        var start = row
        var remaining = following ?? .max
        defer {
            if following == nil {
                // Growing a destination can replace either edge of the chain.
                viewport.chain = edges.chain.pointee
                viewport.navigate(.removed, amount: 0, target: nil)
            }
        }
        while true {
            let available = UInt(page.rows.pointee - start)
            let endsHere = remaining < available
            let count = endsHere ? Int(remaining) + 1 : Int(available)
            let last = UInt16(Int(start) + count - 1)
            invalidate(node)
            if endsHere { reset(page, row: Int(start)) }
            ScreenRowRotation.up(page.headers + Int(start), count: count)
            page.dirty.pointee = true

            if node == first {
                // An unbounded erase preserves pins on the erased row itself.
                let shiftedStart = following == nil ? start + 1 : start
                if shiftedStart <= last {
                    viewport.shiftCache(on: node, from: shiftedStart, through: last, crossesPage: false)
                    ScreenRowRotation.shiftPins(edges.pins, in: node, first: shiftedStart, last: last)
                }
            } else {
                viewport.shiftCache(on: node, from: start, through: last, crossesPage: true)
                crossPagePins(on: node, last: last, dimensions: viewport.dimensions)
            }

            if endsHere { return }
            guard let next = node.pointee.next else {
                reset(page, row: Int(last))
                return
            }
            let incoming = borrow(next)
            copyBoundary(from: incoming, to: node, destination: page)
            remaining -= available
            node = next
            page = incoming
            start = 0
        }
    }

    private func removeRange(on node: PageChain.Page, start: UInt16, end: UInt16, history: Bool) {
        let page = borrow(node)
        let count = end - start
        let oldRows = page.rows.pointee
        let kept = oldRows - count
        invalidate(node)
        for y in Int(start)..<Int(kept) {
            let old = page.headers[y]
            page.headers[y] = page.headers[y + Int(count)] | EraseRowFlag.dirty
            page.headers[y + Int(count)] = old
        }
        page.retire(from: kept, end: oldRows)
        let pins = edges.pins.pointee
        for index in 0..<pins.count {
            let pin = pins.items[index]!
            guard pin.pointee.node == UnsafeMutableRawPointer(node), pin.pointee.y >= start else { continue }
            if pin.pointee.y >= end {
                pin.pointee.y -= count
            } else {
                if start == kept, let next = node.pointee.next {
                    pin.pointee.node = UnsafeMutableRawPointer(next)
                    pin.pointee.y = 0
                } else { pin.pointee.y = min(start, kept - 1) }
                pin.pointee.x = 0
                if history { pin.pointee.garbage = true }
            }
        }
    }

    func clearHistory() {
        if growth.clearEmptyHistory(height: edges.activeRows) { return }
        growth.count.mark()
        let first = PagePosition(node: edges.chain.pointee.first!, y: 0, x: 0, garbage: false)
        let last = PagePosition.locate(edge: edges.chain.pointee.last!, distance: UInt(edges.activeRows) + 1,
                                       fromEnd: true, dimensions: growth.dimensions)!
        growth.fixViewport(afterRemoving: remove(from: first, through: last, history: true))
    }

    func remove(from first: PagePosition, through last: PagePosition, history: Bool) -> Int {
        var node = first.node!
        var start = first.y
        var erased = 0
        while true {
            let next = node.pointee.next
            let size = pages.header(node).pointee.size.rows
            let final = node == last.node
            let end = final ? last.y + 1 : size
            guard start < end else { break }
            erased += Int(end - start)
            if start == 0 && end == size {
                if let anchor = next ?? node.pointee.prev {
                    pages.remove(node, state: edges, expired: history, reanchor: anchor)
                } else {
                    invalidate(node)
                    let header = pages.resident(node)
                    ScreenPageHeader.reset(header)
                    header.pointee.size.rows = 0
                }
            } else { removeRange(on: node, start: start, end: end, history: history) }
            if final { break }
            node = next!
            start = 0
        }
        edges.total.pointee -= erased
        if !history {
            var state = growth
            guard pages.grow(&state, count: erased, width: grid.pointee.cols) else { return -1 }
        }
        // Erasing active content leaves every historical viewport row in place.
        return history ? erased : 0
    }
}

nonisolated extension HistoryTail {
    func clearEmptyHistory(height: UInt16) -> Bool {
        guard count.total.pointee == Int(height) else { return false }
        // Every surviving pin is in the active area when history is empty.
        count.mark()
        viewport.pointee.garbage = false
        viewportMode = .active
        return true
    }
}
