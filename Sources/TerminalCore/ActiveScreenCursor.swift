// The cursor and its registered pin live in the screen. A page replacement may
// redirect that pin while a style or hyperlink is being acquired.
nonisolated struct ActiveScreenCursor {
    typealias Cursor = UnsafeMutablePointer<ActiveCursorStorage>
    typealias Word = UnsafeMutablePointer<UInt64>
    let cursor: Cursor
    let access: UnsafePointer<ActiveCursorAccess>

    var pin: PagePosition { cursor.pointee.page_pin.pointee.coordinates }
    var dimensions: Int { access.pointee.dimensions }

    var background: UInt64 { PageStyleKeys().color(UnsafeRawPointer(cursor.pointer(to: \.style)!), at: .background) }

    var blankCell: UInt64 {
        guard cursor.pointee.style_id != 0 else { return 0 }
        let color = background
        let tag = color & 255
        return tag == 0 ? 0 : (color >> 8) << CellWord.contentShift | (tag + 1)
    }

    func page(_ position: PagePosition) -> UnsafeMutablePointer<PhysicalPageHeader> {
        access.pointee.page(position.node!)
    }

    private func rows(_ position: PagePosition) -> (UnsafeMutableRawPointer, Word) {
        let header = page(position)
        let base = header.pointee.memory.memory!
        return (base, (base + Int(header.pointee.rows)).assumingMemoryBound(to: UInt64.self))
    }

    func location(_ position: PagePosition) -> (row: Word, cell: Word) {
        let (base, list) = rows(position)
        let row = list + Int(position.y)
        let cells = base + Int(UInt32(truncatingIfNeeded: row.pointee))
        return (row, cells.assumingMemoryBound(to: UInt64.self) + Int(position.x))
    }

    func refresh() {
        let result = location(pin)
        cursor.pointee.page_row = result.row
        cursor.pointee.page_cell = result.cell
    }

    static func step(_ cursor: Cursor, by delta: Int32) {
        cursor.pointee.page_cell += Int(delta)
        let amount = UInt16(truncatingIfNeeded: delta)
        cursor.pointee.page_pin.pointee.coordinates.x &+= amount
        cursor.pointee.x &+= amount
    }

    func horizontal(_ x: UInt16) {
        cursor.pointee.page_pin.pointee.coordinates.x = x
        cursor.pointee.page_cell = location(pin).cell
        cursor.pointee.x = x
    }

    func moved(_ delta: Int) -> PagePosition {
        var result = pin
        let remainder = result.moveRows(delta.magnitude, dimensions: dimensions, forward: delta >= 0)
        precondition(remainder == 0)
        return result
    }

    func vertical(_ delta: Int32) {
        let target = moved(Int(delta))
        cursor.pointee.y &+= UInt16(truncatingIfNeeded: delta)
        change(to: target)
    }

    func position(x: UInt16, y: UInt16) {
        let delta = Int(y) - Int(cursor.pointee.y)
        var target = delta == 0 ? pin : moved(delta)
        target.x = x
        cursor.pointee.x = x
        cursor.pointee.y = y
        change(to: target)
    }

    func previousRow(_ count: UInt16, lastCell: Bool) -> Word {
        var target = moved(-Int(count))
        if lastCell { target.x = UInt16(PageDimensions(target.node!, offset: dimensions).columns - 1) }
        let result = location(target)
        return lastCell ? result.cell : result.row
    }

    func previousRows(x: UInt16, through target: UInt16, wrapped: Bool) {
        while cursor.pointee.y > target {
            let origin = pin
            if origin.y == 0 {
                if wrapped && previousRow(1, lastCell: false).pointee & (1 << 32) == 0 { return }
                position(x: x, y: cursor.pointee.y - 1)
                continue
            }
            let count = min(origin.y, cursor.pointee.y - target)
            let reached = TerminalCursor.markPreviousRows(rows(origin).1, from: origin.y, to: origin.y - count, wrapped: wrapped)
            let distance = origin.y - reached
            if distance > 0 { position(x: x, y: cursor.pointee.y - distance) }
            if distance < count { return }
        }
    }

    func releaseReferences(_ old: PagePosition, style: UInt16, link: UInt16) {
        let header = page(old)
        let base = header.pointee.memory.memory!
        if style != 0 {
            let keys = PageStyleKeys()
            let offset = Int(header.pointee.styles.items) + Int(style) * keys.stride + keys.metadataOffset
            let item = (base + offset).assumingMemoryBound(to: PageReferenceItem.self)
            PageReferenceCounts.release(&header.pointee.styles.ledger, &item.pointee.references, 1)
        }
        if link != 0 {
            let items = (base + Int(header.pointee.hyperlink_set.items)).assumingMemoryBound(to: PhysicalHyperlinkItem.self)
            let item = items + Int(link)
            PageReferenceCounts.release(&header.pointee.hyperlink_set.ledger, &item.pointee.metadata.references, 1)
        }
    }

    func change(to target: PagePosition) {
        let old = pin
        let destination = location(target)
        if old.node != target.node || old.y != target.y || old.x != target.x {
            cursor.pointee.page_row.pointee |= 1 << 40
            destination.row.pointee |= 1 << 40
        }
        let crossing = old.node != target.node
        let styled = cursor.pointee.style_id != 0
        let link = cursor.pointee.hyperlink
        let managed = crossing && (styled || link != nil)
        if managed {
            releaseReferences(old, style: cursor.pointee.style_id, link: cursor.pointee.hyperlink_id)
            cursor.pointee.style_id = 0
            cursor.pointee.hyperlink_id = 0
            // Style growth can reload this cursor on a new page before link binding.
            cursor.pointee.hyperlink = nil
        }
        cursor.pointee.page_pin.pointee.coordinates = target
        cursor.pointee.page_row = destination.row
        cursor.pointee.page_cell = destination.cell
        if managed {
            if styled { bindStyle(.crossing) }
            if let link { bindDetachedLink(link, replaced: false) }
            refresh()
        }
    }

    func scrolled(from oldNode: PageChain.Page) {
        let origin = pin
        var target = origin
        if origin.node == oldNode {
            target = moved(1)
        } else {
            // Pruning already moved the registered pin to the new leading row.
            target.x = cursor.pointee.x
        }
        if target.node == origin.node {
            cursor.pointee.page_row.pointee |= 1 << 40
            cursor.pointee.page_pin.pointee.coordinates = target
            refresh()
        } else {
            change(to: target)
        }
        cursor.pointee.page_row.pointee |= 1 << 40
    }

    func restoreReferences() {
        if cursor.pointee.style_id != 0 { bindStyle(.replaced) }
        if let link = cursor.pointee.hyperlink {
            cursor.pointee.hyperlink = nil
            cursor.pointee.hyperlink_id = 0
            bindDetachedLink(link, replaced: true)
        }
    }

    func reload(tail: UnsafePointer<PageChain.Page?>, visibleRows: UInt16) {
        func top() -> PagePosition {
            PagePosition.locate(edge: tail.pointee!, distance: UInt(visibleRows), fromEnd: true, dimensions: dimensions)!
        }
        let start = top()
        var y = start.rowDistance(to: pin, dimensions: dimensions)
        if y < 0 {
            refresh()
            cursor.pointee.x = 0
            cursor.pointee.y = 0
            change(to: start)
            // A managed crossing can replace the tail as well as the tracked pin.
            y = top().rowDistance(to: pin, dimensions: dimensions)
        }
        cursor.pointee.x = pin.x
        cursor.pointee.y = UInt16(y)
        refresh()
    }
}

nonisolated extension ActiveCursorAccess {
    var dimensions: Int { reader.dimensions }

    func residentPage(_ node: PageChain.Page) -> UnsafeMutablePointer<PhysicalPageHeader>? {
        reader.residentPage(node)
    }

    func page(_ node: PageChain.Page) -> UnsafeMutablePointer<PhysicalPageHeader> {
        reader.page(node)
    }
}
