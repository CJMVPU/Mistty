// Dimension-only navigation reads the node without restoring its mapping.
// Readers of cells and row markers restore only the page they are entering.
nonisolated extension ScreenPageReader {
    func residentPage(_ node: PageChain.Page) -> UnsafeMutablePointer<PhysicalPageHeader>? {
        guard node.pointee.cold.encoded == nil else { return nil }
        return node.pointer(to: \.header)!
    }

    func page(_ node: PageChain.Page) -> UnsafeMutablePointer<PhysicalPageHeader> {
        let page = node.pointer(to: \.header)!
        if node.pointee.cold.encoded != nil {
            HistoryPageResidency.makeResident(node.pointer(to: \.cold)!, into: page.pointee.memory, advise: advise)
        }
        return page
    }

    func withPreservedPage<Result>(
        _ node: PageChain.Page, read: (UnsafeMutablePointer<PhysicalPageHeader>) -> Result
    ) -> Result? {
        HistoryPageResidency.withPreservedPage(node.pointer(to: \.header)!, block: node.pointee.cold, read: read)
    }

}

/// Offsets belong to the relocatable page image. Resolve them against the
/// currently borrowed mapping, including temporary copies of a cold page.
nonisolated extension HistoryRawMapping {
    @inline(__always)
    func address<T>(at offset: UInt32, as type: T.Type, count: Int = 1) -> UnsafeMutablePointer<T> {
        let start = Int(offset)
        assert(start <= length && count >= 0 && count <= (length - start) / MemoryLayout<T>.stride)
        assert(start.isMultiple(of: MemoryLayout<T>.alignment))
        return (memory + start).assumingMemoryBound(to: type)
    }

    @inline(__always)
    func cells(for row: UInt64) -> UnsafeMutablePointer<UInt64> {
        address(at: UInt32(truncatingIfNeeded: row), as: UInt64.self)
    }

    func references(table: UInt32, items: UInt32) -> PageReferenceStorage {
        .init(table: address(at: table, as: UInt16.self), items: memory + Int(items))
    }
}

nonisolated extension PhysicalPageHeader {
    var mutableRows: UnsafeMutablePointer<UInt64> {
        memory.address(at: rows, as: UInt64.self, count: Int(capacity.rows))
    }

    var rowHeaders: UnsafePointer<UInt64> { UnsafePointer(mutableRows) }

    var hyperlinkItems: UnsafeMutablePointer<PhysicalHyperlinkItem> {
        memory.address(at: hyperlink_set.items, as: PhysicalHyperlinkItem.self)
    }
}
