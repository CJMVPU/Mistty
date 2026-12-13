// A variation selector or grapheme continuation can change the width of its
// base after printing. Reborrow the tracked cursor after any page replacement.
nonisolated extension TerminalScalarWriter {
    enum ClusterResult { case separate, handled, failed }

    func continueCluster(_ next: UInt32) -> ClusterResult {
        let column = Int(cursor.pointee.x)
        let right = column > screen.pointee.right ? Int(screen.pointee.columns) - 1 : Int(screen.pointee.right)
        let current = cursor.pointee.page_cell!
        let wrap = screen.pointee.wrap
        var left = wrap ? (cursor.pointee.pending_wrap != 0 ? 0 : 1) : (column == right && ContentRow.scalar(current.pointee) != 0 ? 0 : 1)
        if current[-left] & CellWord.wide == 2 << 42 { left += 1 }
        guard left <= column else { return .separate }
        let baseColumn = column - left
        let base = current - left
        let scalar = ContentRow.scalar(base.pointee)
        guard scalar != 0 else { return .separate }
        let suffix = base.pointee & CellWord.contentTag == 1 ? cell(at: baseColumn).suffix : .init(start: nil, count: 0)
        let effect = TerminalGrapheme.continuation(base: scalar, suffix: suffix, next: next)
        switch effect {
        case .separate: return .separate
        case .ignore: return .handled
        case .wide where base.pointee & CellWord.wide != 1 << 42:
            return widen(baseColumn, right: right, scalar: scalar, next: next)
        case .narrow where base.pointee & CellWord.wide == 1 << 42:
            base.pointee &= ~CellWord.wide
            if baseColumn + 1 < Int(screen.pointee.columns) { base[1] &= ~CellWord.wide }
            move(to: min(baseColumn + 1, right))
            cursor.pointee.pending_wrap = 0
        default: break
        }
        cursor.pointee.page_row.pointee |= EraseRowFlag.dirty
        return append(next, at: baseColumn) ? .handled : .failed
    }

    private func widen(_ column: Int, right: Int, scalar: UInt32, next: UInt32) -> ClusterResult {
        var baseColumn = column
        var edge = right
        let base = cursor.pointee.page_cell! + (column - Int(cursor.pointee.x))
        if column == edge {
            // The original column is restored even when autowrap is off.
            move(to: column)
            guard screen.pointee.wrap else { return .handled }
            let atScreenEdge = right == Int(screen.pointee.columns) - 1
            if atScreenEdge { cursor.pointee.page_row.pointee |= 1 << 32 }
            let hasSuffix = base.pointee & CellWord.contentTag == 1
            if hasSuffix {
                let codepointBits = UInt64(0x1fffff) << CellWord.contentShift
                base.pointee = (base.pointee & ~(CellWord.wide | codepointBits)) | (atScreenEdge ? 3 << 42 : 0)
            } else {
                write(0, width: atScreenEdge ? 3 : 0)
            }
            guard wrapLine() else { return .failed }
            baseColumn = Int(cursor.pointee.x)
            edge = Int(screen.pointee.right)
            write(scalar, width: 1)
            if hasSuffix, !transfer(from: right, to: baseColumn) { return .failed }
        } else {
            base.pointee = (base.pointee & ~CellWord.wide) | 1 << 42
        }

        let tail = baseColumn + 1
        move(to: tail)
        write(0, width: 2)
        if tail == edge { cursor.pointee.pending_wrap = 1 } else { move(to: tail + 1) }
        cursor.pointee.page_row.pointee |= EraseRowFlag.dirty
        return append(next, at: baseColumn) ? .handled : .failed
    }

    private func transfer(from source: Int, to destination: Int) -> Bool {
        var previous = cursor.pointee.page_pin.pointee.coordinates
        guard previous.moveRows(1, dimensions: operations.pointee.access.pointee.dimensions, forward: false) == 0 else { return true }
        previous.x = UInt16(source)
        let storage = active.location(previous)
        let old = ScalarGraphemeCell(page: ScalarPage(active.page(previous)), cell: storage.cell, row: storage.row)
        let target = cell(at: destination)
        if old.page.base == target.page.base {
            old.graphemes.map.move(from: old.key, to: target.key)
            old.cell.pointee &= ~CellWord.contentTag
            target.cell.pointee |= 1
            target.row.pointee |= EraseRowFlag.grapheme
        } else {
            // Only the destination can grow while appending. Reacquire it after
            // each append, and retain the source suffix until all scalars fit.
            for cp in old.suffix where !append(cp, at: destination) { return false }
            old.graphemes.clear(old.key, arena: old.page.arena)
        }
        let cells = UnsafeBufferPointer(start: old.cell - source, count: Int(screen.pointee.columns))
        if !cells.contains(where: { $0 & CellWord.contentTag == 1 }) { old.row.pointee &= ~EraseRowFlag.grapheme }
        return true
    }
}
