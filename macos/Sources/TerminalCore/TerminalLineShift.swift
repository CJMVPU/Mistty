// IL and DL walk destinations in opposite directions to preserve overlapping
// moves. A row descriptor is valid until a cross-page clone grows its storage.
nonisolated extension ActiveScrollFields {
    func shift(grid: CursorGrid, region: CursorRegion, count: UInt, down: Bool) -> UInt16 {
        guard count > 0, grid.y >= region.top, grid.y <= region.bottom,
              grid.x >= region.left, grid.x <= region.right else { return 0 }
        let height = region.bottom - grid.y + 1
        let distance = UInt16(min(count, UInt(height)))
        let full = region.left == 0 && region.right == grid.columns - 1
        let active = ActiveScreenCursor(cursor: cursor, access: access)
        images_dirty.pointee = true
        let origin = active.pin
        let last = moved(origin, rows: height - 1, forward: true)
        if full {
            var node = origin.node!
            while true {
                node.pointee.serial = history.grid.pointee.page_serial
                history.grid.pointee.page_serial += 1
                if node == last.node { break }
                node = node.pointee.next!
            }
        }
        var destination = down ? last : origin
        var remaining = height
        let step = down ? -1 : 1
        while remaining > 0 {
            let target = LineShiftRows(active, at: destination, region: region, full: full, blank: active.blankCell)
            let available = down ? destination.y + 1 : target.height - destination.y
            var advance = min(remaining, available)
            if remaining <= distance {
                target.blank(start: 0, count: Int(advance), step: step)
            } else {
                let source = moved(destination, rows: distance, forward: !down)
                if source.node != destination.node {
                    target.prepare(target.first)
                    let other = LineShiftRows(active, at: source, region: region, full: full, blank: 0)
                    other.prepare(other.first)
                    active.copyRow(from: source, to: &destination, left: region.left, end: region.right + 1, revision: revision)
                    active.location(destination).row.pointee |= EraseRowFlag.dirty
                    advance = 1
                } else {
                    advance = min(advance, remaining - distance, down ? source.y + 1 : target.height - source.y)
                    target.apply(source: target.first + (Int(source.y) - Int(destination.y)), count: Int(advance), step: step)
                    if remaining - advance == distance {
                        let blanks = min(distance, available - advance)
                        target.blank(start: Int(advance), count: Int(blanks), step: step)
                        advance += blanks
                    }
                }
            }
            remaining -= advance
            if remaining > 0 { destination = moved(destination, rows: advance, forward: !down) }
        }
        revision.pointee &+= UInt64(distance)
        active.position(x: region.left, y: grid.y)
        cursor.pointee.pending_wrap = 0
        return distance
    }

    private func moved(_ origin: PagePosition, rows: UInt16, forward: Bool) -> PagePosition {
        var result = origin
        let remainder = result.moveRows(UInt(rows), dimensions: access.pointee.dimensions, forward: forward)
        precondition(remainder == 0)
        return result
    }
}

private nonisolated struct LineShiftRows {
    let memory: UnsafeMutableRawPointer
    let first: UnsafeMutablePointer<UInt64>
    let range: ScreenEraseRange
    let full: Bool

    let height: UInt16

    init(_ cursor: ActiveScreenCursor, at position: PagePosition, region: CursorRegion, full: Bool, blank: UInt64) {
        let page = ScalarPage(cursor.page(position))
        memory = page.base
        first = (memory + Int(page.header.pointee.rows)).assumingMemoryBound(to: UInt64.self) + Int(position.y)
        height = page.header.pointee.size.rows
        range = page.eraseRange(blank: blank, rows: 1, left: region.left, end: region.right + 1)
        self.full = full
    }

    // Keep styles and links on halves of a wide glyph cut by a margin. Only
    // the scalar and its grapheme suffix disappear when the glyph is split.
    private func clearWide(_ cell: UnsafeMutablePointer<UInt64>, row: UnsafeMutablePointer<UInt64>,
                           cells: UnsafeMutablePointer<UInt64>) {
        if cell.pointee & CellWord.contentTag == 1 {
            let key = UInt32(UnsafeMutableRawPointer(cell) - memory)
            PageGraphemes(base: memory, layout: range.graphemes).clear(key, arena: range.arena)
            let all = UnsafeBufferPointer(start: cells, count: Int(range.columns))
            if !all.contains(where: { $0 & CellWord.contentTag == 1 }) { row.pointee &= ~EraseRowFlag.grapheme }
        }
        cell.pointee &= ~(CellWord.wide | (UInt64(0x1fffff) << CellWord.contentShift))
    }

    func prepare(_ row: UnsafeMutablePointer<UInt64>) {
        let cells = (memory + Int(UInt32(truncatingIfNeeded: row.pointee))).assumingMemoryBound(to: UInt64.self)
        let last = Int(range.columns) - 1
        if range.end == range.columns || range.left < 2, cells[last] & CellWord.wide == CellWord.wide {
            cells[last] &= ~CellWord.wide
        }
        if full {
            row.pointee &= ~(UInt64(3) << 32) // wrap and wrap continuation
            return
        }
        let left = Int(range.left)
        let right = Int(range.end) - 1
        if cells[left] & CellWord.wide == UInt64(2) << 42 {
            clearWide(cells + left - 1, row: row, cells: cells)
            cells[left] &= ~CellWord.wide
        }
        if cells[right] & CellWord.wide == UInt64(1) << 42 {
            clearWide(cells + right, row: row, cells: cells)
            cells[right + 1] &= ~CellWord.wide
        }
    }

    func blank(start: Int, count: Int, step: Int) {
        var erase = range
        erase.whole_rows = full
        for index in start..<(start + count) {
            let destination = first + index * step
            prepare(destination)
            _ = ScreenRowErase(range: erase, memory: memory).run(rows: destination)
            destination.pointee |= EraseRowFlag.dirty
        }
    }

    func apply(source: UnsafeMutablePointer<UInt64>, count: Int, step: Int) {
        var erase = range
        erase.blank = 0 // Moved-from cells take the default empty value.
        let movement = ScreenCellMovement(memory: memory, graphemes: erase.graphemes, hyperlinks: erase.hyperlinks.map)
        for index in 0..<count {
            let destination = first + index * step
            let incoming = source + index * step
            prepare(destination)
            prepare(incoming)
            if full {
                let old = destination.pointee
                destination.pointee = incoming.pointee
                incoming.pointee = old
            } else {
                movement.move(incoming, left: Int(erase.left), to: destination, range: erase)
            }
            destination.pointee |= EraseRowFlag.dirty
        }
    }
}

nonisolated extension ActiveScreenCursor {
    // The source lives on a different page. A metadata allocation can replace
    // the destination and rebind the cursor, so borrow that row again on retry.
    func copyRow(from source: PagePosition, to destination: inout PagePosition, left: UInt16, end: UInt16,
                 revision: UnsafeMutablePointer<UInt64>) {
        precondition(source.node != destination.node)
        revision.pointee &+= 1
        let input = HistoryPageView(borrowing: page(source))
        while true {
            let output = HistoryPageView(borrowing: page(destination))
            do {
                try output.rowCopier(from: input, left: left, end: end)
                    .copy(sourceRow: input.headers + Int(source.y), to: output.headers + Int(destination.y))
                return
            } catch {
                let status = adjustPage(error.capacityDimension, target: &destination)
                // The region has already moved. Returning would publish a partial row shift.
                precondition(status == .success, "Cannot grow destination page during row shift")
            }
        }
    }
}
