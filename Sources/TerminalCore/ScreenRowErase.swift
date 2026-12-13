import Darwin

nonisolated enum EraseRowFlag {
    static let grapheme: UInt64 = 1 << 34
    static let styled: UInt64 = 1 << 35
    static let hyperlink: UInt64 = 1 << 36
    static let placeholder: UInt64 = 1 << 39
    static let dirty: UInt64 = 1 << 40
    static let managed = grapheme | styled | hyperlink
    static let cellProtected: UInt64 = 1 << 44
}

nonisolated struct ScreenRowErase {
    let range: ScreenEraseRange
    let memory: UnsafeMutableRawPointer

    func run(rows: UnsafeMutablePointer<UInt64>) -> Int {
        var spans = 0
        for index in 0..<Int(range.rows) {
            let header = rows + index
            let offset = UInt32(truncatingIfNeeded: header.pointee)
            let cells = (memory + Int(offset)).assumingMemoryBound(to: UInt64.self)
            if range.respect_protected {
                spans += eraseUnprotected(header, cells)
            } else {
                erase(header, cells, Int(range.left)..<Int(range.end))
                spans += 1
            }
            if range.whole_rows {
                let flags = range.respect_protected ? header.pointee : UInt64(offset)
                header.pointee = flags | EraseRowFlag.dirty
            }
        }
        return spans
    }

    private func releaseEntries(_ cells: UnsafeMutablePointer<UInt64>, count: Int, flags: UInt64, protected: Bool) {
        if flags & EraseRowFlag.grapheme != 0 {
            let store = PageGraphemes(base: memory, layout: range.graphemes)
            let start = UnsafeMutableRawPointer(cells) - memory
            for index in 0..<count {
                let word = cells[index]
                if word & CellWord.contentTag == 1, !protected || word & EraseRowFlag.cellProtected == 0 {
                    store.clear(UInt32(start + index * 8), arena: range.arena)
                }
            }
        }
        if flags & EraseRowFlag.hyperlink != 0 {
            let links = PageHyperlinks(base: memory, store: range.hyperlinks)
            let start = UnsafeMutableRawPointer(cells) - memory
            for index in 0..<count {
                let word = cells[index]
                if word & CellWord.hyperlink != 0, !protected || word & EraseRowFlag.cellProtected == 0 {
                    links.clear(UInt32(start + index * 8))
                }
            }
        }
        if flags & EraseRowFlag.styled != 0 {
            let styles = PageStyleReferences(items: range.style_items, ledger: range.style_ledger)
            var index = 0
            while index < count {
                let cell = cells[index]
                let id = CellWord.style(cell)
                let first = index
                index += 1
                if id == 0 || (protected && cell & EraseRowFlag.cellProtected != 0) { continue }
                while index < count, CellWord.style(cells[index]) == id, !protected || cells[index] & EraseRowFlag.cellProtected == 0 {
                    index += 1
                }
                styles.releaseRun(id, count: UInt16(index - first))
            }
        }
    }

    private func eraseUnprotected(_ header: UnsafeMutablePointer<UInt64>, _ cells: UnsafeMutablePointer<UInt64>) -> Int {
        if header.pointee & (EraseRowFlag.managed | EraseRowFlag.placeholder) == 0 {
            var spans = 0
            var previousWasProtected = true
            for index in Int(range.left)..<Int(range.end) {
                let protected = cells[index] & EraseRowFlag.cellProtected != 0
                if !protected {
                    if previousWasProtected { spans += 1 }
                    cells[index] = range.blank
                }
                previousWasProtected = protected
            }
            return spans
        }
        let span = Int(range.left)..<Int(range.end)
        let selected = UnsafeBufferPointer(start: cells + span.lowerBound, count: span.count)
        if !selected.contains(where: { $0 & EraseRowFlag.cellProtected != 0 }) {
            guard !span.isEmpty else { return 0 }
            erase(header, cells, span)
            return 1
        }

        let flags = header.pointee
        var needsRelease = flags & EraseRowFlag.managed != 0
        var spans = 0
        var previousWasProtected = true
        var lastSpanStyled = false
        for index in span {
            let cell = cells[index]
            let protected = cell & EraseRowFlag.cellProtected != 0
            if !protected {
                if needsRelease, CellWord.style(cell) != 0 || cell & CellWord.hyperlink != 0 || cell & CellWord.contentTag == 1 {
                    releaseEntries(cells + index, count: span.upperBound - index, flags: flags, protected: true)
                    needsRelease = false
                }
                if previousWasProtected {
                    spans += 1
                    lastSpanStyled = false
                }
                lastSpanStyled = lastSpanStyled || CellWord.style(cell) != 0
                cells[index] = range.blank
            }
            previousWasProtected = protected
        }
        if spans > 0, flags & EraseRowFlag.managed != 0 {
            // Partial erases test style before filling the last contiguous span.
            let styled = lastSpanStyled ? flags & EraseRowFlag.styled : 0
            header.pointee = remainingFlags(flags, cells: cells) | styled
        }
        return spans
    }

    func erase(
        _ header: UnsafeMutablePointer<UInt64>, _ cells: UnsafeMutablePointer<UInt64>, _ span: Range<Int>
    ) {
        var flags = header.pointee
        let full = span.count == Int(range.columns)
        if flags & EraseRowFlag.managed != 0 {
            releaseEntries(cells + span.lowerBound, count: span.count, flags: flags, protected: false)
            if full {
                flags &= ~EraseRowFlag.managed
            } else {
                flags = remainingFlags(flags, cells: cells)
            }
        }
        if full, flags & EraseRowFlag.placeholder != 0, !range.whole_rows || range.respect_protected {
            let tagAndScalar = UInt64(0x1fffff) << CellWord.contentShift | 2
            let placeholder = UInt64(0x10eeee) << CellWord.contentShift
            if !UnsafeBufferPointer(start: cells, count: span.count).contains(where: { $0 & tagAndScalar == placeholder }) {
                flags &= ~EraseRowFlag.placeholder
            }
        }
        header.pointee = flags
        // The background cell encodes RGB or palette inline and owns no style.
        if range.blank == 0 {
            memset(cells + span.lowerBound, 0, span.count * MemoryLayout<UInt64>.stride)
        } else {
            (cells + span.lowerBound).update(repeating: range.blank, count: span.count)
        }
    }

    // The sparse grapheme and hyperlink stores clear their tags on release.
    // Styles can keep a conservative row flag until the next partial erase.
    func remainingFlags(_ flags: UInt64, cells: UnsafePointer<UInt64>) -> UInt64 {
        let required = flags & EraseRowFlag.managed
        var present: UInt64 = 0
        for index in 0..<Int(range.columns) {
            let cell = cells[index]
            if cell & CellWord.contentTag == 1 { present |= EraseRowFlag.grapheme }
            if cell & CellWord.hyperlink != 0 { present |= EraseRowFlag.hyperlink }
            if CellWord.style(cell) != 0 { present |= EraseRowFlag.styled }
            if present & required == required { return flags }
        }
        return flags & (~EraseRowFlag.managed | present)
    }
}

nonisolated extension ActiveScreenCursor {
    // A scroll-clear may replace the tail page. Resolve both endpoints from
    // the live tracked cursor only after the scroll has committed.
    func activeRow(_ row: UInt16) -> PagePosition {
        moved(Int(row) - Int(cursor.pointee.y))
    }

    func clearRows(from first: PagePosition, through last: PagePosition, blank: UInt64,
                   selective: Bool, revision: UnsafeMutablePointer<UInt64>) {
        revision.pointee &+= 1
        var position = first
        while true {
            let page = ScalarPage(self.page(position))
            let size = page.header.pointee.size
            let isLast = position.node == last.node
            let count = (isLast ? last.y + 1 : size.rows) - position.y
            var range = page.eraseRange(blank: blank, rows: count, left: 0, end: size.cols)
            range.whole_rows = true
            range.respect_protected = selective
            let rows = (page.base + Int(page.header.pointee.rows)).assumingMemoryBound(to: UInt64.self)
            let erased = ScreenRowErase(range: range, memory: page.base).run(rows: rows + Int(position.y))
            revision.pointee &+= UInt64(erased) + (selective ? UInt64(count) : 0)
            if isLast { return }
            position = .init(node: position.node.pointee.next!, y: 0, x: 0, garbage: false)
        }
    }
}

nonisolated extension ClearHistory {
    // Only the active screen can move into history. Stop before inspecting
    // the previous page when all visible rows are empty.
    private func occupiedRows(in pages: HistoryPageChain) -> Int {
        var remaining = Int(grid.pointee.rows)
        var node = grid.pointee.pages.last!
        while remaining > 0 {
            let page = ScalarPage(pages.resident(node))
            let size = page.header.pointee.size
            let end = Int(size.rows)
            let columns = Int(min(grid.pointee.cols, size.cols))
            for row in stride(from: end - 1, through: end - min(remaining, end), by: -1) {
                let offset = UInt32(truncatingIfNeeded: page.header.pointee.rowHeaders[row])
                let cells = (page.base + Int(offset)).assumingMemoryBound(to: UInt64.self)
                if CellWord.contentEnd(cells, count: columns) != 0 { return remaining }
                remaining -= 1
            }
            if remaining > 0 { node = node.pointee.prev! }
        }
        return 0
    }

    mutating func scrollClear() -> Bool {
        let pages = HistoryPageChain(context: storage)
        let count = occupiedRows(in: pages)
        var growth = grid.growth(dimensions: storage.dimensions, mode: .retain)
        return pages.grow(&growth, count: count, width: grid.pointee.cols)
    }

    mutating func scrollClear(active: ActiveScreenCursor, revision: UnsafeMutablePointer<UInt64>,
                              imagesDirty: UnsafeMutablePointer<Bool>) -> Bool {
        revision.pointee &+= 1
        let previous = active.pin.node
        let success = scrollClear()
        // Growth may have made progress before a later page allocation failed.
        if active.pin.node != previous {
            active.cursor.pointee.page_pin.pointee.coordinates.garbage = false
            active.restoreReferences()
        }
        active.reload(tail: grid.pointer(to: \.pages.last)!, visibleRows: grid.pointee.rows)
        imagesDirty.pointee = true
        return success
    }
}
