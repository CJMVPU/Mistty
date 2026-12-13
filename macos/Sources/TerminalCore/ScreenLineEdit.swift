// The caller lends the cursor row and resolves a neighbor only when a
// soft-wrapped wide character touches the edge of this row.
nonisolated struct ScreenLineEdit {
    let current: ScreenEditRow
    let cursor: Int
    let left: Int
    let right: Int
    let pendingWrap: UnsafeMutablePointer<UInt8>
    let protected: Bool
    let active: ActiveScreenCursor
    var revision: UInt64 = 0

    private static let wrap: UInt64 = 1 << 32
    private static let continuation: UInt64 = 1 << 33
    private static let wide: UInt64 = 1 << 42
    private static let tail: UInt64 = 2 << 42
    private static let head: UInt64 = 3 << 42

    private mutating func clear(_ row: ScreenEditRow, _ span: Range<Int>, respecting protection: Bool = false) {
        var layout = row.range
        layout.left = UInt16(span.lowerBound)
        layout.end = UInt16(span.upperBound)
        layout.respect_protected = protection
        let runs = ScreenRowErase(range: layout, memory: row.memory).run(rows: row.header)
        revision += 1 + (protection ? UInt64(runs) : 0)
    }

    private mutating func resetWrap() {
        revision += 1
        pendingWrap.pointee = 0
        guard current.header.pointee & Self.wrap != 0 else { return }
        current.header.pointee &= ~Self.wrap
        active.withEditNeighbor(forward: true) { $0.header.pointee &= ~Self.continuation }
        let last = current.columns - 1
        if current.width(at: last) == Self.head { clear(current, last..<(last + 1)) }
    }

    /// Remove both halves when an edit would leave half of a double-width
    /// glyph. A glyph at column zero can have a spacer on the preceding page.
    private mutating func split(at column: Int, respecting protection: Bool) {
        revision += 1
        if column == current.columns {
            let last = column - 1
            if current.header.pointee & Self.wrap != 0, current.width(at: last) == Self.head,
               !protection || !current.isProtected(at: last) { clear(current, last..<column) }
            return
        }
        if column <= 1, current.header.pointee & Self.continuation != 0,
           current.width(at: 0) == Self.wide, !protection || !current.isProtected(at: 0) {
            active.withEditNeighbor(forward: false) { previous in
                let last = previous.columns - 1
                guard previous.width(at: last) == Self.head else { return }
                clear(previous, last..<(last + 1))
                previous.header.pointee |= EraseRowFlag.dirty
            }
        }
        if column > 0, current.width(at: column - 1) == Self.wide,
           !protection || !current.isProtected(at: column - 1) { clear(current, (column - 1)..<(column + 1)) }
    }

    private mutating func shift(_ count: Int, inserting: Bool) {
        if inserting { pendingWrap.pointee = 0 }
        guard count > 0, cursor >= left, cursor <= right else { return }
        let space = right - cursor + 1
        let blanks = min(count, space)
        let moving = space - blanks
        if inserting {
            if current.width(at: cursor) == Self.tail { clear(current, (cursor - 1)..<(cursor + 1)) }
            if current.width(at: right) == Self.wide { clear(current, right..<(right + 2)) }
            if moving > 0, current.width(at: cursor + moving - 1) == Self.wide {
                clear(current, (cursor + moving - 1)..<(cursor + moving + 1))
            }
        } else {
            split(at: cursor, respecting: false)
            split(at: cursor + blanks, respecting: false)
            split(at: right + 1, respecting: false)
        }

        var layout = current.range
        layout.left = UInt16(inserting ? cursor : cursor + moving)
        layout.end = layout.left + UInt16(blanks)
        ScreenCellMovement(memory: current.memory, graphemes: layout.graphemes, hyperlinks: layout.hyperlinks.map)
            .shiftAndClear(row: current.header, count: moving, rightward: inserting, range: layout)
        revision += 1
        if !inserting { resetWrap() }
        current.header.pointee |= EraseRowFlag.dirty
    }

    private mutating func eraseCharacters(_ count: Int) {
        var end = cursor + min(max(1, count), current.columns - cursor)
        if end < current.columns, current.width(at: end - 1) == Self.wide { end += 1 }
        split(at: cursor, respecting: protected)
        split(at: end, respecting: protected)
        resetWrap()
        current.header.pointee |= EraseRowFlag.dirty
        clear(current, cursor..<end, respecting: protected)
    }

    private mutating func eraseLine(_ direction: UInt8) {
        let span: Range<Int>
        switch direction {
        case 0:
            let start = cursor > 0 && current.width(at: cursor) == Self.tail ? cursor - 1 : cursor
            span = start..<current.columns
            resetWrap()
        case 1:
            span = 0..<(cursor + (current.width(at: cursor) == Self.wide ? 2 : 1))
        default:
            span = 0..<current.columns
            resetWrap()
        }
        pendingWrap.pointee = 0
        current.header.pointee |= EraseRowFlag.dirty
        clear(current, span, respecting: protected)
    }

    mutating func apply(_ command: UInt8, count: Int) -> UInt64 {
        switch command {
        case UInt8(ascii: "@"): shift(count, inserting: true)
        case UInt8(ascii: "P"): shift(count, inserting: false)
        case UInt8(ascii: "X"): eraseCharacters(count)
        case 0...2: eraseLine(command)
        default: preconditionFailure("unknown line edit")
        }
        return revision
    }
}

nonisolated extension ScreenEditRow {

    fileprivate var columns: Int { Int(range.columns) }
    private var cells: UnsafePointer<UInt64> {
        let offset = UInt32(truncatingIfNeeded: header.pointee)
        return UnsafePointer(memory.advanced(by: Int(offset)).assumingMemoryBound(to: UInt64.self))
    }
    fileprivate func width(at column: Int) -> UInt64 { cells[column] & CellWord.wide }
    fileprivate func isProtected(at column: Int) -> Bool { cells[column] & EraseRowFlag.cellProtected != 0 }
}
