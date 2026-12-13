// Dimension-only navigation reads the node without restoring its mapping.
// Readers of cells and row markers restore only the page they are entering.
nonisolated extension ScreenPageReader {
    func residentPage(_ node: PageChain.Page) -> UnsafeMutablePointer<PhysicalPageHeader>? {
        let raw = UnsafeMutableRawPointer(node)
        guard raw.load(fromByteOffset: residency, as: UnsafeRawPointer?.self) == nil else { return nil }
        return (raw + header).assumingMemoryBound(to: PhysicalPageHeader.self)
    }

    func page(_ node: PageChain.Page) -> UnsafeMutablePointer<PhysicalPageHeader> {
        let raw = UnsafeMutableRawPointer(node)
        let page = (raw + header).assumingMemoryBound(to: PhysicalPageHeader.self)
        let block = (raw + residency).assumingMemoryBound(to: HistoryCompressedBlock.self)
        if block.pointee.encoded != nil {
            HistoryPageResidency.makeResident(block, into: page.pointee.memory, advise: advise)
        }
        return page
    }

    func withPreservedPage<Result>(
        _ node: PageChain.Page, allocator: HistoryBlockAllocator, read: (UnsafeMutablePointer<PhysicalPageHeader>) -> Result
    ) -> Result? {
        let raw = UnsafeMutableRawPointer(node)
        let page = (raw + header).assumingMemoryBound(to: PhysicalPageHeader.self)
        let block = raw.load(fromByteOffset: residency, as: HistoryCompressedBlock.self)
        return HistoryPageResidency.withPreservedPage(page, block: block, allocator: allocator, read: read)
    }

}

nonisolated extension PhysicalPageHeader {
    var rowHeaders: UnsafePointer<UInt64> {
        (UnsafeRawPointer(memory.memory!) + Int(rows)).assumingMemoryBound(to: UInt64.self)
    }
}
