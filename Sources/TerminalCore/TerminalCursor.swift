nonisolated struct CursorLocation {
    let x: UInt16
    let y: UInt16
}

nonisolated enum TerminalCursor {
    static func backward(_ position: UInt16, lower: UInt16, count: UInt) -> UInt16 {
        let limit: UInt16 = position >= lower ? lower : 0
        return min(position - limit, max(1, UInt16(clamping: count)))
    }

    static func forward(_ position: UInt16, upper: UInt16, length: UInt16, count: UInt) -> UInt16 {
        let limit = position <= upper ? upper : length - 1
        return min(limit - position, max(1, UInt16(clamping: count)))
    }

    static func carriageReturn(_ x: UInt16, left: UInt16, origin: Bool) -> UInt16 {
        origin || x >= left ? left : 0
    }

    static func position(grid: CursorGrid, region: CursorRegion, row: UInt, column: UInt, origin: Bool) -> CursorLocation {
        func coordinate(_ request: UInt, from start: UInt16, through end: UInt16) -> UInt16 {
            start + min(end - start, UInt16(clamping: max(1, request) - 1))
        }
        return CursorLocation(
            x: coordinate(column, from: origin ? region.left : 0, through: origin ? region.right : grid.columns - 1),
            y: coordinate(row, from: origin ? region.top : 0, through: origin ? region.bottom : grid.rows - 1)
        )
    }

    static func setMargins(_ region: inout CursorRegion, limit: UInt16, first: UInt, last: UInt,
                           horizontal: Bool, origin: Bool) -> CursorLocation? {
        let start = max(1, first)
        let end = last == 0 ? UInt(limit) : min(UInt(limit), last)
        guard start < end else { return nil }
        if horizontal {
            region.left = UInt16(start - 1)
            region.right = UInt16(end - 1)
        } else {
            region.top = UInt16(start - 1)
            region.bottom = UInt16(end - 1)
        }
        return origin ? CursorLocation(x: region.left, y: region.top) : CursorLocation(x: 0, y: 0)
    }

    enum Crossing: UInt8 {
        case jump, previous, wrappedPrevious
    }

    // The physical row header stores the soft-wrap bit above its relative
    // cells offset. Both ends of every successful row transition become dirty.
    static func markPreviousRows(_ rows: UnsafeMutablePointer<UInt64>, from: UInt16, to: UInt16, wrapped: Bool) -> UInt16 {
        let dirty = UInt64(1) << 40
        let softWrap = UInt64(1) << 32
        var row = from
        while row > to {
            let previous = rows + Int(row - 1)
            if wrapped, previous.pointee & softWrap == 0 { break }
            previous.pointee |= dirty
            row -= 1
        }
        if row != from { rows[Int(from)] |= dirty }
        return row
    }

    static func reverseOnPage(
        grid: CursorGrid, region: CursorRegion, modes: UInt8, count: UInt, rows: UnsafeMutablePointer<UInt64>
    ) -> CursorLocation {
        reverse(grid: grid, region: region, modes: modes, count: count) { fromX, fromY, toX, toY, kind in
            if kind == .jump {
                if fromX != toX || fromY != toY {
                    rows[Int(fromY)] |= UInt64(1) << 40
                    rows[Int(toY)] |= UInt64(1) << 40
                }
                return toY
            }
            return markPreviousRows(rows, from: fromY, to: toY, wrapped: kind == .wrappedPrevious)
        }
    }

    // Physical row transitions mark both rows dirty and transfer the cursor's
    // style and hyperlink when a page boundary is crossed. Keep those visits
    // in order even if an extended reverse wrap returns to the starting row.
    static func reverse(
        grid: CursorGrid, region: CursorRegion, modes: UInt8, count: UInt,
        cross: (_ fromX: UInt16, _ fromY: UInt16, _ toX: UInt16, _ toY: UInt16, _ kind: Crossing) -> UInt16
    ) -> CursorLocation {
        var remaining = max(count, 1)
        let extended = modes & 1 != 0
        if modes & 2 != 0 {
            remaining -= 1
            if remaining == 0 { return CursorLocation(x: grid.x, y: grid.y) }
        }
        let left: UInt16 = grid.x < region.left ? 0 : region.left
        var x = grid.x
        var y = grid.y
        if !extended, x == left, y <= region.top {
            if y < region.top { y = cross(left, y, left, region.top, .jump) }
            return CursorLocation(x: left, y: y)
        }
        while remaining > 0 {
            let distance = min(x - left, UInt16(clamping: remaining))
            remaining -= UInt(distance)
            x -= distance
            if remaining == 0 { break }

            if y == region.top {
                guard extended else { break }
                y = cross(left, y, region.right, region.bottom, .jump)
                x = region.right
                remaining -= 1
                if region.top == region.bottom {
                    // Another complete lap visits this same row and page.
                    remaining %= UInt(region.right - left) + 1
                }
                continue
            }
            // Above the scrolling region there is no row above row zero.
            guard y > 0 else { break }
            let lower: UInt16 = y > region.top ? region.top : 0
            let width = UInt(region.right - left) + 1
            let available = y - lower
            let rows: UInt16 = available == 1 || remaining <= width ? 1 : min(available, UInt16(clamping: 1 + (remaining - 1) / width))
            let target = y - rows
            y = cross(left, y, region.right, target, extended ? .previous : .wrappedPrevious)
            guard y == target else { return CursorLocation(x: left, y: y) }
            x = region.right
            remaining -= 1 + UInt(rows - 1) * width
        }
        return CursorLocation(x: x, y: y)
    }
}

nonisolated extension ActiveScreenCursor {
    // Resolve these catalog entries once. Cursor commands only read the live bit word.
    private static let origin = TerminalMode.origin.mask
    private static let wraparound = TerminalMode.wraparound.mask
    private static let reverseWrap = TerminalMode.reverseWrap.mask
    private static let extendedWrap = TerminalMode.reverseWrapExtended.mask
    private static let horizontalMargins = TerminalMode.enableLeftAndRightMargin.mask

    private func move(to target: CursorLocation) {
        if target.y == cursor.pointee.y {
            Self.step(cursor, by: Int32(target.x) - Int32(cursor.pointee.x))
        } else {
            position(x: target.x, y: target.y)
        }
    }

    func move(_ command: TerminalCursorCommand, geometry: UnsafeMutablePointer<TerminalGeometry>,
              modes: UInt64, first: UInt, second: UInt) {
        let grid = CursorGrid(x: cursor.pointee.x, y: cursor.pointee.y, columns: geometry.pointee.cols, rows: geometry.pointee.rows)
        let region = geometry.pointee.scrolling_region
        let origin = modes & Self.origin != 0
        if command == .topAndBottomMargin || command == .leftAndRightMargin {
            let horizontal = command == .leftAndRightMargin
            if horizontal && modes & Self.horizontalMargins == 0 { return }
            guard let target = TerminalCursor.setMargins(&geometry.pointee.scrolling_region, limit: horizontal ? grid.columns : grid.rows,
                                                         first: first, last: second, horizontal: horizontal, origin: origin) else { return }
            cursor.pointee.pending_wrap = 0
            move(to: target)
            return
        }

        let pending = cursor.pointee.pending_wrap != 0
        cursor.pointee.pending_wrap = 0
        switch command {
        case .cursorUp, .previousLine:
            vertical(-Int32(TerminalCursor.backward(grid.y, lower: region.top, count: first)))
            if command == .previousLine { horizontal(TerminalCursor.carriageReturn(cursor.pointee.x, left: region.left, origin: origin)) }
        case .cursorDown, .nextLine:
            vertical(Int32(TerminalCursor.forward(grid.y, upper: region.bottom, length: grid.rows, count: first)))
            if command == .nextLine { horizontal(TerminalCursor.carriageReturn(cursor.pointee.x, left: region.left, origin: origin)) }
        case .carriageReturn:
            horizontal(TerminalCursor.carriageReturn(cursor.pointee.x, left: region.left, origin: origin))
        case .cursorRight:
            Self.step(cursor, by: Int32(TerminalCursor.forward(grid.x, upper: region.right, length: grid.columns, count: first)))
        case .cursorLeft:
            let extended = modes & Self.extendedWrap != 0
            if modes & Self.wraparound != 0 && (extended || modes & Self.reverseWrap != 0) {
                reverse(grid: grid, region: region, flags: (pending ? 2 : 0) | (extended ? 1 : 0), count: first)
            } else {
                Self.step(cursor, by: -Int32(TerminalCursor.backward(grid.x, lower: 0, count: first)))
            }
        case .cursorPos, .cursorCol, .cursorRow, .cursorColRelative, .cursorRowRelative:
            let row = UInt(grid.y) + 1
            let col = UInt(grid.x) + 1
            let request: (UInt, UInt) = switch command {
            case .cursorCol: (row, first)
            case .cursorRow: (first, col)
            case .cursorColRelative: (row, min(UInt(UInt16.max), col + first))
            case .cursorRowRelative: (min(UInt(UInt16.max), row + first), col)
            default: (first, second)
            }
            move(to: TerminalCursor.position(grid: grid, region: region, row: request.0, column: request.1, origin: origin))
        case .topAndBottomMargin, .leftAndRightMargin: break
        }
    }

    private func reverse(grid: CursorGrid, region: CursorRegion, flags: UInt8, count: UInt) {
        let pin = cursor.pointee.page_pin.pointee.coordinates
        let header = page(pin)
        if pin.y >= grid.y, header.pointee.size.rows - pin.y >= grid.rows - grid.y {
            let rows = (header.pointee.memory.memory! + Int(header.pointee.rows)).assumingMemoryBound(to: UInt64.self)
            move(to: TerminalCursor.reverseOnPage(grid: grid, region: region, modes: flags, count: count, rows: rows + Int(pin.y - grid.y)))
            return
        }
        let target = TerminalCursor.reverse(grid: grid, region: region, modes: flags, count: count) { fromX, _, toX, toY, kind in
            if kind == .jump {
                Self.step(cursor, by: Int32(fromX) - Int32(cursor.pointee.x))
                position(x: toX, y: toY)
            } else {
                previousRows(x: toX, through: toY, wrapped: kind == .wrappedPrevious)
            }
            return cursor.pointee.y
        }
        move(to: target)
    }
}
