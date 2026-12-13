// Packed cells move together with their sparse metadata. A row shift owns the
// whole traversal so overlapping ranges are visited in the required order.
nonisolated struct ScreenCellMovement {
    let memory: UnsafeMutableRawPointer
    let graphemes: PageCellMap<PageGraphemes.Suffix>
    let hyperlinks: PageCellMap<UInt16>

    init(memory: UnsafeMutableRawPointer, graphemes: PageCellMapLayout, hyperlinks: PageCellMapLayout) {
        self.memory = memory
        self.graphemes = .init(base: memory, layout: graphemes)
        self.hyperlinks = .init(base: memory, layout: hyperlinks)
    }

    private func offset(_ cell: UnsafeMutablePointer<UInt64>) -> UInt32 {
        UInt32(UnsafeMutableRawPointer(cell) - memory)
    }

    func shiftAndClear(row: UnsafeMutablePointer<UInt64>, count: Int, rightward: Bool, range: ScreenEraseRange) {
        let cells = (memory + Int(UInt32(truncatingIfNeeded: row.pointee))).assumingMemoryBound(to: UInt64.self)
        let distance = Int(range.end - range.left)
        let start = rightward ? Int(range.left) : Int(range.left) - count
        let source = cells + (rightward ? start : start + distance)
        let target = cells + (rightward ? start + distance : start)
        if row.pointee & (EraseRowFlag.managed | EraseRowFlag.placeholder) != 0 {
            // Release only the cells that leave the scroll region. Each
            // surviving metadata entry moves directly to its final column.
            var dropped = range
            dropped.left = UInt16(rightward ? start + count : start)
            dropped.end = dropped.left + UInt16(distance)
            _ = ScreenRowErase(range: dropped, memory: memory).run(rows: row)
            if row.pointee & (EraseRowFlag.grapheme | EraseRowFlag.hyperlink) != 0 {
                for step in 0..<count {
                    let index = rightward ? count - step - 1 : step
                    moveMetadata(from: source + index, to: target + index)
                }
            }
        }
        if count > 0 { UnsafeMutableRawPointer(target).copyMemory(from: source, byteCount: count * 8) }
        (cells + Int(range.left)).update(repeating: range.blank, count: distance)
    }

    private func moveMetadata(from source: UnsafeMutablePointer<UInt64>, to target: UnsafeMutablePointer<UInt64>) {
        let word = source.pointee
        if word & CellWord.contentTag == 1 { graphemes.move(from: offset(source), to: offset(target)) }
        if word & CellWord.hyperlink != 0 { hyperlinks.move(from: offset(source), to: offset(target)) }
    }

    func move(_ sourceRow: UnsafeMutablePointer<UInt64>, left: Int, to destinationRow: UnsafeMutablePointer<UInt64>, range: ScreenEraseRange) {
        let count = Int(range.end - range.left)
        let source = (memory + Int(UInt32(truncatingIfNeeded: sourceRow.pointee))).assumingMemoryBound(to: UInt64.self) + left
        let target = (memory + Int(UInt32(truncatingIfNeeded: destinationRow.pointee))).assumingMemoryBound(to: UInt64.self) + Int(range.left)
        _ = ScreenRowErase(range: range, memory: memory).run(rows: destinationRow)
        let tracked = EraseRowFlag.managed | EraseRowFlag.placeholder
        if sourceRow.pointee & tracked == 0 {
            UnsafeMutableRawPointer(target).copyMemory(from: source, byteCount: count * 8)
        } else {
            let tagAndScalar = UInt64(0x1fffff) << CellWord.contentShift | 2
            let placeholder = UInt64(0x10eeee) << CellWord.contentShift
            var flags: UInt64 = 0
            for index in 0..<count {
                let src = source + index
                let dst = target + index
                let word = src.pointee
                if word & CellWord.contentTag == 1 {
                    graphemes.move(from: offset(src), to: offset(dst))
                    flags |= EraseRowFlag.grapheme
                }
                if word & CellWord.hyperlink != 0 {
                    hyperlinks.move(from: offset(src), to: offset(dst))
                    flags |= EraseRowFlag.hyperlink
                }
                if CellWord.style(word) != 0 { flags |= EraseRowFlag.styled }
                if word & tagAndScalar == placeholder { flags |= EraseRowFlag.placeholder }
                dst.pointee = word
            }
            destinationRow.pointee |= flags
        }
        UnsafeMutableRawPointer(source).initializeMemory(as: UInt8.self, repeating: 0, count: count * 8)
        if count == Int(range.columns) { sourceRow.pointee &= ~tracked }
    }
}
