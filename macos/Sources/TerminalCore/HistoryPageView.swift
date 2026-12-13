// A view borrows the resident page header and the typed stores in its
// mapping. It is valid only until its owning node is released.
nonisolated extension HistoryPageView {
    init(borrowing header: UnsafeMutablePointer<PhysicalPageHeader>) {
        let page = ScalarPage(header)
        let base = page.base
        let value = header.pointee
        func storage(table: UInt32, items: UInt32) -> PageReferenceStorage {
            .init(table: (base + Int(table)).assumingMemoryBound(to: UInt16.self), items: base + Int(items))
        }
        func bounds(_ layout: ReferenceLayout) -> PageReferenceBounds {
            .init(capacity: UInt16(layout.cap), mask: layout.table_mask)
        }
        let style = value.styles, link = value.hyperlink_set, arena = value.string_alloc
        let styleStore = storage(table: style.table, items: style.items)
        self.init(memory: base, headers: (base + Int(value.rows)).assumingMemoryBound(to: UInt64.self),
                  columns: header.pointer(to: \.size.cols), rows: header.pointer(to: \.size.rows),
                  dirty: header.pointer(to: \.dirty),
                  range: page.eraseRange(blank: 0, rows: 1, left: 0, end: value.size.cols),
                  styles: .init(source_items: UnsafeRawPointer(styleStore.items), destination: styleStore,
                                ledger: page.styles.ledger, bounds: bounds(style.layout)),
                  links: .init(values: storage(table: link.table, items: link.items), bounds: bounds(link.layout),
                               ledger: header.pointer(to: \.hyperlink_set.ledger),
                               strings: .init(bitmap: arena.bitmap, chunks: arena.chunks, word_count: arena.bitmap_count,
                                              search_start: header.pointer(to: \.string_alloc.search_start))))
    }

    var exactCapacity: HistoryCapacity { capacity(from: 0, to: rows.pointee) }

    func capacity(from start: UInt16, to end: UInt16) -> HistoryCapacity {
        PageRowFootprint(source: memory, graphemes: .init(base: memory, layout: range.graphemes),
                         links: .init(base: memory, layout: range.hyperlinks.map), linkItems: links.values.items)
            .capacity(rows: .init(start: headers + Int(start), count: Int(end - start)), columns: columns.pointee)
    }

    var graphemeBytes: UInt64 {
        let arena = range.arena
        let bitmap = (memory + Int(arena.bitmap)).assumingMemoryBound(to: UInt64.self)
        var chunks = 0
        for index in 0..<arena.word_count { chunks += bitmap[index].nonzeroBitCount }
        return UInt64(chunks * 16)
    }

    func copyRows(from source: Self, start: UInt16, end: UInt16, suffix: Bool) throws(RowCopyError) {
        rows.pointee = end - start
        if !suffix { columns.pointee = source.columns.pointee }
        let copy = rowCopier(from: source)
        for index in 0..<Int(end - start) { try copy.copy(sourceRow: source.headers + Int(start) + index, to: headers + index) }
        if !suffix { dirty.pointee = source.dirty.pointee }
    }

    func rowCopier(from source: Self, left: UInt16 = 0, end: UInt16 = .max) -> ScreenRowCopy {
        var destination = range
        destination.columns = columns.pointee
        destination.left = left
        destination.end = min(end, columns.pointee, source.columns.pointee)
        var transfer = styles
        transfer.source_items = UnsafeRawPointer(source.range.style_items)
        return ScreenRowCopy(destination: memory, source: source.memory, range: destination, sourceColumns: Int(source.columns.pointee),
                             sourceGraphemes: .init(base: source.memory, layout: source.range.graphemes),
                             destinationGraphemes: .init(base: memory, layout: range.graphemes),
                             sourceLinks: .init(base: source.memory, layout: source.range.hyperlinks.map),
                             destinationLinks: .init(base: memory, store: range.hyperlinks), styles: PageStyleTransfer(transfer),
                             links: .init(base: memory, store: links), sourceLinkItems: source.links.values.items)
    }

    func retire(from start: UInt16, end: UInt16) {
        var removed = range
        removed.rows = end - start
        removed.whole_rows = true
        _ = ScreenRowErase(range: removed, memory: memory).run(rows: headers + Int(start))
        rows.pointee = start
    }
}
