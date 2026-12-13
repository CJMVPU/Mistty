// Single-scalar writes and bulk output use the same page words and reference
// stores. A plain cell needs no page description, scans, or allocation.
nonisolated struct ScalarCellWrite {
    let cell: UnsafeMutablePointer<UInt64>
    let row: UnsafeMutablePointer<UInt64>
    let value: UInt64
    let hyperlink: UInt16

    var repairWidth: Bool {
        let old = cell.pointee & CellWord.wide
        return old != (value & CellWord.wide) && (old == 1 << 42 || old == 2 << 42)
    }

    func changeStyle(_ styles: PageStyleReferences) {
        let after = CellWord.style(value)
        styles.transfer(from: CellWord.style(cell.pointee), to: after, count: 1)
        if after != 0 { row.pointee |= EraseRowFlag.styled }
    }

    func store() {
        cell.pointee = value
        if (value >> CellWord.contentShift) & 0x1fffff == 0x10eeee {
            row.pointee |= EraseRowFlag.placeholder
        }
    }

    func apply(memory: UnsafeMutableRawPointer, range: ScreenEraseRange, previousTail: UnsafeMutablePointer<UInt64>?) -> UInt8 {
        let column = Int(range.left)
        let cells = cell - column
        let erase = ScreenRowErase(range: range, memory: memory)
        let old = cell.pointee
        let key = UInt32(UnsafeMutableRawPointer(cell) - memory)
        var result: UInt8 = 0
        if repairWidth {
            let neighbor = old & CellWord.wide == 1 << 42 ? column + 1 : column - 1
            if neighbor >= 0, neighbor < Int(range.columns) {
                erase.erase(row, cells, neighbor..<(neighbor + 1))
                result = 1
                if let tail = previousTail, tail.pointee & CellWord.wide == 3 << 42 {
                    tail.pointee &= ~CellWord.wide
                }
            }
        }

        var cleared: UInt64 = 0
        if old & CellWord.contentTag == 1 {
            PageGraphemes(base: memory, layout: range.graphemes).clear(key, arena: range.arena)
            cleared |= EraseRowFlag.grapheme
        }
        if CellWord.style(old) != CellWord.style(value) {
            changeStyle(.init(items: range.style_items!, ledger: range.style_ledger!))
        }
        store()
        if hyperlink != 0 {
            let links = PageHyperlinks(base: memory, store: range.hyperlinks)
            if links.set(key, row: row, id: hyperlink) { links.retain(hyperlink) } else { result |= 2 }
        } else if old & CellWord.hyperlink != 0 {
            PageHyperlinks(base: memory, store: range.hyperlinks).clear(key)
            cleared |= EraseRowFlag.hyperlink
        }
        if cleared != 0 { row.pointee &= ~cleared | erase.remainingFlags(cleared, cells: cells) }
        return result
    }
}
