// Track the active top and cursor in the same registry as application pins so
// they follow the transaction's coordinate rewrites and rollback.
nonisolated struct ReflowAnchors {
    var top: PinSlot?
    var cursor: PinSlot?
    var remaining = 0
    var wrapped = 0
}

nonisolated struct ReflowAnchorGrid {
    let grid: PageGridResize
    let rows: UInt16
    let columns: UInt16
    let y: UInt16
    private var dimensions: Int { grid.dimensions }
    private var store: PinStore { UnsafeMutablePointer(mutating: grid.pins) }
    private var x: UInt16 { grid.cursor_x }

    private func grow(_ count: Int) -> Bool {
        var growth = grid.growthState()
        return grid.pages.grow(&growth, count: count, width: grid.state.pointee.cols)
    }

    private var active: PagePosition {
        PagePosition.locate(edge: grid.chain.pointee.last!, distance: UInt(rows), fromEnd: true, dimensions: dimensions)!
    }

    private func position(of slot: PinSlot) -> PagePosition {
        PagePosition(node: slot.pointee.node!.assumingMemoryBound(to: ScreenPageLinks.self),
                     y: slot.pointee.y, x: slot.pointee.x, garbage: slot.pointee.garbage)
    }

    private func cursor(from top: PagePosition) -> PagePosition? {
        if let slot = grid.cursor_pin { return position(of: slot) }
        var target = top
        guard x < columns, target.moveRows(UInt(y), dimensions: dimensions, forward: true) == 0,
              UInt(x) < PageDimensions(target.node!, offset: dimensions).columns else { return nil }
        target.x = x
        return target
    }

    // A suspended page's rows may move when borrowed. Count its headers before
    // touching another page, including the cursor row and the active top row.
    private func continuations(from top: PagePosition, through cursor: PagePosition) -> Int {
        guard top.rowDistance(to: cursor, dimensions: dimensions) >= 0 else { return 0 }
        var count = 0
        var page = cursor.node!
        var last = Int(cursor.y)
        while true {
            let headers = grid.reader.pointee.page(page).pointee.rowHeaders
            let first = page == top.node ? Int(top.y) : 0
            for row in first...last where headers[row] & (1 << 33) != 0 { count += 1 }
            if page == top.node { return count }
            page = page.pointee.prev!
            last = Int(PageDimensions(page, offset: dimensions).rows) - 1
        }
    }

    func capture() -> ReflowAnchors? {
        var result = ReflowAnchors()
        guard !grid.pull_scrollback || grid.has_cursor else { return result }
        let top = active
        func track(_ position: PagePosition) -> PinSlot? {
            let slot = TrackedPins.create(store, grid.allocator)
            slot?.pointee.setPosition(position)
            return slot
        }
        if !grid.pull_scrollback {
            guard let slot = track(top) else { return nil }
            result.top = slot
        }
        guard grid.has_cursor, let position = cursor(from: top) else { return result }
        result.wrapped = continuations(from: top, through: position)
        guard let slot = grid.cursor_pin ?? track(position) else {
            release(result)
            return nil
        }
        result.cursor = slot
        result.remaining = max(0, Int(rows) - Int(y) - 1)
        return result
    }

    func release(_ anchors: ReflowAnchors) {
        if let cursor = anchors.cursor, cursor != grid.cursor_pin { TrackedPins.release(store, cursor) }
        if let top = anchors.top { TrackedPins.release(store, top) }
    }

    func restore(_ anchors: ReflowAnchors) -> Bool {
        var total = 0
        var next = grid.chain.pointee.first
        while let page = next, total < rows {
            total += Int(PageDimensions(page, offset: dimensions).rows)
            next = page.pointee.next
        }
        if total < rows, !grow(Int(rows) - total) { return false }
        guard grid.history.growth.viewportMode == .pin || anchors.top != nil || anchors.cursor != nil else { return true }
        let top = active
        if grid.history.growth.viewportMode == .pin, top.rowDistance(to: grid.history.growth.viewport.pointee, dimensions: dimensions) >= 0 {
            grid.history.growth.viewportMode = .active
        }
        if let oldTop = anchors.top {
            let padding = top.rowDistance(to: position(of: oldTop), dimensions: dimensions)
            return padding <= 0 || grow(padding)
        }
        guard let slot = anchors.cursor else { return true }
        let cursor = position(of: slot)
        let row = top.rowDistance(to: cursor, dimensions: dimensions)
        guard row >= 0 else { return true }
        let extraWraps = max(0, continuations(from: top, through: cursor) - anchors.wrapped)
        let remaining = max(0, Int(rows) - row - 1)
        let padding = anchors.remaining - extraWraps - remaining
        return padding <= 0 || grow(padding)
    }
}
