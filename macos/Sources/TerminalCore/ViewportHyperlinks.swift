// The caller holds the terminal lock while a viewport borrows its live row pins.
// IDs are page-local. Interning guarantees that each live key has one ID per page.
nonisolated struct ViewportHyperlinks {
    let rows: UnsafeBufferPointer<PagePosition>
    let columns: UInt16
    let access: UnsafePointer<ActiveCursorAccess>

    func matches(x: UInt16, y: UInt32, emit: (UInt32, UInt16, UInt16) -> Bool) -> Bool {
        guard x < columns, Int(y) < rows.count else { return true }
        let selected = rows[Int(y)]
        let source = HistoryPageView(borrowing: access.pointee.page(selected.node!))
        let offset = UInt32(truncatingIfNeeded: source.headers[Int(selected.y)])
        let key = offset + UInt32(x) * 8
        guard (source.memory + Int(key)).load(as: UInt64.self) & CellWord.hyperlink != 0,
              let id = PageCellMap<UInt16>(base: source.memory, layout: source.range.hyperlinks.map).lookup(key) else { return true }
        let entry = source.links.values.items + Int(id) * MemoryLayout<PhysicalHyperlinkItem>.stride

        var index = 0
        while index < rows.count {
            let node = rows[index].node!
            let page = HistoryPageView(borrowing: access.pointee.page(node))
            let match = node == selected.node ? id : PageHyperlinkInterner(base: page.memory, store: page.links).find(entry, source: source.memory)
            let links = PageCellMap<UInt16>(base: page.memory, layout: page.range.hyperlinks.map)
            repeat {
                let row = page.headers[Int(rows[index].y)]
                if match != 0, row & EraseRowFlag.hyperlink != 0,
                   !emitMatches(row: row, index: UInt32(index), base: page.memory, links: links, match: match, emit: emit) { return false }
                index += 1
            } while index < rows.count && rows[index].node == node
        }
        return true
    }

    private func emitMatches(row: UInt64, index: UInt32, base: UnsafeRawPointer, links: PageCellMap<UInt16>,
                             match: UInt16, emit: (UInt32, UInt16, UInt16) -> Bool) -> Bool {
        let offset = UInt32(truncatingIfNeeded: row)
        let cells = (base + Int(offset)).assumingMemoryBound(to: UInt64.self)
        var start: UInt16?
        for column in 0..<columns {
            if cells[Int(column)] & CellWord.hyperlink != 0 && links.lookup(offset + UInt32(column) * 8) == match {
                if start == nil { start = column }
            } else if let first = start {
                guard emit(index, first, column) else { return false }
                start = nil
            }
        }
        guard let start else { return true }
        return emit(index, start, columns)
    }
}
