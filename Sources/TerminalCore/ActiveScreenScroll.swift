import Darwin

nonisolated struct ActiveScreenScroll {
    enum Operation: UInt8 { case bottom, above, region }
    let borrow: UnsafePointer<ActiveScrollFields>
    private var fields: ActiveScrollFields { self.borrow.pointee }

    private var grid: UnsafeMutablePointer<ScreenGridStorage> { fields.history.grid }
    private var cursor: ActiveScreenCursor.Cursor { fields.cursor }
    private var active: ActiveScreenCursor { .init(cursor: cursor, access: fields.access) }
    private var pin: PagePosition { cursor.pointee.page_pin.pointee.coordinates }

    func run(_ operation: Operation, limit: UInt16) -> Bool {
        fields.revision.pointee &+= 1
        switch operation {
        case .bottom:
            return scrollBottom()
        case .above:
            cursor.pointee.page_row.pointee |= EraseRowFlag.dirty
            if cursor.pointee.y == grid.pointee.rows - 1 { return run(.bottom, limit: 0) }
            return scrollAbove()
        case .region:
            return scrollRegion(limit)
        }
    }

    private func growHistory() -> Int8 {
        // A full or compressed tail and a budget crossing enter the storage
        // transaction. Reading the header alone must leave cold history intact.
        if let page = fields.access.pointee.residentPage(grid.pointee.pages.last!),
           grid.rowCount.expose(page, active: grid.pointee.rows, requested: 1) == 1 {
            return 0
        }
        let edit = fields.history
        var tail = grid.growth(dimensions: edit.dimensions, mode: .retain)
        guard HistoryPageChain(context: edit.storage).grow(&tail, count: 1, width: grid.pointee.cols) else { return -1 }
        return tail.appended == nil ? 0 : 1
    }

    private func scrollBottom() -> Bool {
        fields.images_dirty.pointee = true
        if fields.no_history {
            if grid.pointee.rows == 1 {
                clearRow(pin, reset: true)
                return true
            }
            return eraseKeepingCursor(from: 0, limit: 0)
        }
        let original = pin.node!
        guard growHistory() >= 0 else { return false }
        active.scrolled(from: original)
        if active.background != 0 { clearRow(pin, reset: false) }
        return true
    }

    // Growing history moves the active boundary. Rotating only the suffix below
    // the cursor preserves its screen coordinates without moving old scrollback.
    private func scrollAbove() -> Bool {
        let grew = growHistory()
        guard grew >= 0 else { return false }
        var destination = pin
        let remaining = destination.moveRows(1, dimensions: fields.access.pointee.dimensions, forward: true)
        precondition(remaining == 0)
        if grew == 0 && pin.node == grid.pointee.pages.last {
            // The new zero row is already the last row of this mapping.
            cursor.pointee.page_pin.pointee.coordinates = destination
            rotateSuffix(destination, invalidate: true)
        } else {
            // Binding a style or hyperlink while crossing a page can replace it.
            active.change(to: destination)
            var node = grid.pointee.pages.last!
            var fresh = grew != 0
            while node != pin.node {
                var first = PagePosition(node: node, y: 0, x: 0, garbage: false)
                rotateSuffix(first, invalidate: !fresh)
                let previous = node.pointee.prev!
                let last = UInt16(PageDimensions(previous, offset: active.dimensions).rows - 1)
                let source = PagePosition(node: previous, y: last, x: 0, garbage: false)
                active.copyRow(from: source, to: &first, left: 0, end: grid.pointee.cols, revision: fields.revision)
                active.page(first).pointee.dirty = true
                node = first.node.pointee.prev!
                fresh = false
            }
            rotateSuffix(pin, invalidate: true)
            clearRow(pin, reset: true)
        }
        active.refresh()
        fillBackground()
        return true
    }

    private func invalidate(_ node: PageChain.Page) {
        node.pointee.serial = grid.pointee.page_serial
        grid.pointee.page_serial += 1
    }

    private func rotateSuffix(_ start: PagePosition, invalidate renew: Bool) {
        if renew { invalidate(start.node!) }
        let page = ScalarPage(active.page(start))
        let first = (page.base + Int(page.header.pointee.rows)).assumingMemoryBound(to: UInt64.self) + Int(start.y)
        ScreenRowRotation.down(first, count: Int(page.header.pointee.size.rows - start.y))
        page.header.pointee.dirty = true
    }

    private func clearRow(_ position: PagePosition, reset: Bool) {
        let page = ScalarPage(active.page(position))
        let row = (page.base + Int(page.header.pointee.rows)).assumingMemoryBound(to: UInt64.self) + Int(position.y)
        let range = page.eraseRange(blank: active.blankCell, rows: 1, left: 0, end: page.header.pointee.size.cols)
        _ = ScreenRowErase(range: range, memory: page.base).run(rows: row)
        if reset { row.pointee = UInt64(UInt32(truncatingIfNeeded: row.pointee)) | EraseRowFlag.dirty }
        fields.revision.pointee &+= 1
    }

    private func fillBackground() {
        let blank = active.blankCell
        guard blank != 0 else { return }
        let rowStart = cursor.pointee.page_cell! - Int(cursor.pointee.x)
        let columns = PageDimensions(pin.node!, offset: fields.access.pointee.dimensions).columns
        rowStart.update(repeating: blank, count: Int(min(UInt(grid.pointee.cols), columns)))
    }

    private func eraseKeepingCursor(from top: UInt16, limit: UInt16) -> Bool {
        // Erase shifts all pins. The cursor stays on the physical bottom row,
        // where it still owns its style and hyperlink references.
        let original = pin
        let edit = fields.history
        let start = PagePosition.locate(edge: grid.pointee.pages.last!, distance: UInt(grid.pointee.rows - top), fromEnd: true, dimensions: edit.dimensions)!
        edit.shift(from: start, following: limit > 0 ? UInt(limit) : nil)
        cursor.pointee.page_pin.pointee.coordinates = original
        active.refresh()
        fillBackground()
        return true
    }

    private func scrollRegion(_ limit: UInt16) -> Bool {
        let bottom = pin
        guard bottom.y >= limit else { return eraseKeepingCursor(from: cursor.pointee.y - limit, limit: limit) }
        let node = bottom.node!
        let first = bottom.y - limit
        let page = ScalarPage(active.page(bottom))
        let rows = (page.base + Int(page.header.pointee.rows)).assumingMemoryBound(to: UInt64.self) + Int(first)
        if rows.pointee & EraseRowFlag.managed == 0 && active.blankCell == 0 {
            let offset = UInt32(truncatingIfNeeded: rows.pointee)
            memset(page.base + Int(offset), 0, Int(page.header.pointee.size.cols) * MemoryLayout<UInt64>.stride)
            rows.pointee = UInt64(offset) | EraseRowFlag.dirty
        } else {
            var position = bottom
            position.y = first
            clearRow(position, reset: true)
        }
        invalidate(node)
        ScreenRowRotation.up(rows, count: Int(limit) + 1)
        page.header.pointee.dirty = true

        if grid.pointee.viewport == ScreenViewport.Mode.pin.rawValue, grid.pointee.viewport_pin_row_offset.valid {
            let view = grid.pointee.viewport_pin.pointee.coordinates
            if view.node == node, view.y >= first, view.y <= bottom.y, view.y != 0 { grid.pointee.viewport_pin_row_offset.value -= 1 }
        }
        ScreenRowRotation.shiftPins(grid.pointer(to: \.tracked_pins)!, in: node, first: first, last: bottom.y, except: cursor.pointee.page_pin)
        let row = rows + Int(limit)
        cursor.pointee.page_row = row
        let cells = page.base + Int(UInt32(truncatingIfNeeded: row.pointee))
        cursor.pointee.page_cell = cells.assumingMemoryBound(to: UInt64.self) + Int(cursor.pointee.x)
        return true
    }
}
