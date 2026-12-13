// Keep a two-cell write atomic on the direct path. If either half owns
// resources, the caller borrows the managed row and commits each half in order.
nonisolated enum ScalarPrint {
    enum Command { case finished, narrow, wide, blank, wrap, insert, wrapBlank, wrapHead
        func result(_ column: Int, pending: Bool = false) -> Result { Result(command: self, column: column, pending: pending) }
    }

    struct Result { let command: Command; let column: Int; let pending: Bool }
    struct Bounds { let column, columns, left, right: UInt16 }
    struct Input { let codepoint: UInt32; let width, flags: UInt8 }

    enum Flag {
        static let wrap: UInt8 = 1
        static let insert: UInt8 = 2
        static let pending: UInt8 = 4
        static let direct: UInt8 = 8
        static let wrapped: UInt8 = 16
    }

    static func accepts(_ old: UInt64, value: UInt64) -> Bool {
        guard old & CellWord.contentTag != 1, old & CellWord.hyperlink == 0, CellWord.style(old) == CellWord.style(value) else { return false }
        let width = old & CellWord.wide
        return width == 0 || width == 3 << 42 || width == (value & CellWord.wide)
    }

    /// A nonnegative result counts cells to the left. Malformed input (-1)
    /// is logged by the terminal; cluster mode (-2) quietly handles its own input.
    static func combiningTarget(cell: UnsafePointer<UInt64>, column: UInt16, wrapsHere: Bool, cluster: Bool) -> Int8 {
        if cluster { return -2 }
        var left = wrapsHere ? 0 : 1
        guard left <= column else { return -1 }
        if cell[-left] & CellWord.wide == 2 << 42 { left += 1 }
        guard left <= column else { return -1 }
        let previous = cell[-left]
        guard previous & CellWord.contentTag < 2, (previous >> CellWord.contentShift) & 0x1fffff != 0 else { return -1 }
        return Int8(left)
    }

    static func print(cell: UnsafeMutablePointer<UInt64>, row: UnsafeMutablePointer<UInt64>, pen: UInt64,
                      bounds: Bounds, input: Input) -> Result {
        let column = Int(bounds.column)
        let wrap = input.flags & Flag.wrap != 0
        if wrap, input.flags & Flag.pending != 0 { return Command.wrap.result(column) }
        let width = Int(input.width)
        if input.flags & Flag.insert != 0, column + width < Int(bounds.columns) { return Command.insert.result(column) }
        let right = bounds.column > bounds.right && input.flags & Flag.wrapped == 0 ? Int(bounds.columns) - 1 : Int(bounds.right)
        let direct = input.flags & Flag.direct != 0
        if width == 1 {
            row.pointee |= EraseRowFlag.dirty
            let value = pen | UInt64(input.codepoint) << CellWord.contentShift
            let end = column == right ? column : column + 1
            if direct, accepts(cell.pointee, value: value) {
                ScalarCellWrite(cell: cell, row: row, value: value, hyperlink: 0).store()
                return Command.finished.result(end, pending: column == right)
            }
            return Command.narrow.result(end, pending: column == right)
        }
        if right <= Int(bounds.left) {
            row.pointee |= EraseRowFlag.dirty
            return Command.blank.result(column == right ? column : column + 1, pending: column == right)
        }
        if column == right {
            guard wrap else { return Command.finished.result(column) }
            if right == Int(bounds.columns) - 1 {
                row.pointee |= 1 << 32
                return Command.wrapHead.result(column)
            }
            return Command.wrapBlank.result(column)
        }
        row.pointee |= EraseRowFlag.dirty
        let base = pen | UInt64(input.codepoint) << CellWord.contentShift | 1 << 42
        let tail = pen | 2 << 42
        let pending = column + 1 == right
        let end = column + (pending ? 1 : 2)
        if direct, accepts(cell.pointee, value: base), accepts(cell[1], value: tail) {
            ScalarCellWrite(cell: cell, row: row, value: base, hyperlink: 0).store()
            cell[1] = tail
            return Command.finished.result(end, pending: pending)
        }
        return Command.wide.result(end, pending: pending)
    }
}
