// Physical storage for one history page. Allocating a page, checking whether
// growth fits, and fitting rows during reflow all use the same layout.
nonisolated struct PageStoreLayout {
    let stores: ScreenPageStores
    let regions: ScreenPageLayout

    @inline(__always)
    init(_ capacity: HistoryCapacity) {
        let links = Int(capacity.hyperlink_bytes) / MemoryLayout<PhysicalHyperlinkItem>.stride
        let graphemeChunks = (Int(capacity.grapheme_bytes) + 15) / 16
        stores = ScreenPageStores(
            styles: Self.references(Int(capacity.styles), stride: PageStyleKeys().stride, alignment: 4),
            grapheme_allocator: Self.arena(Int(capacity.grapheme_bytes), chunk: 16),
            grapheme_map: Self.map(slots: Self.roundSlots(graphemeChunks), stride: 16, alignment: 8),
            strings: Self.arena(Int(capacity.string_bytes), chunk: 32),
            hyperlinks: Self.references(links, stride: MemoryLayout<PhysicalHyperlinkItem>.stride,
                                        alignment: MemoryLayout<PhysicalHyperlinkItem>.alignment),
            hyperlink_map: Self.map(slots: Self.roundSlots((links * 16 * 5 + 3) / 4), stride: 2, alignment: 2)
        )
        regions = ScreenPageMemory.layout(columns: capacity.cols, rows: capacity.rows, stores: stores)
    }

    // Rounded mapping bytes left after reserving the unchanged side tables.
    private var gridBudget: Int {
        regions.total - (regions.hyperlink_map + stores.hyperlink_map.total_size - regions.styles)
    }

    var maximumColumns: UInt16? {
        let header = ScreenPageMemory.align(ScreenPageMemory.word, to: ScreenPageMemory.cellAlignment)
        guard gridBudget > header else { return nil }
        return UInt16(clamping: (gridBudget - header) / ScreenPageMemory.word)
    }

    static func adjust(_ capacity: inout HistoryCapacity, columns: UInt16) -> Bool {
        let budget = Self(capacity).gridBudget
        let word = ScreenPageMemory.word
        let stride = Int(columns) * word
        var rows = min(Int(UInt16.max), budget / (word + stride))
        // The first estimate counts packed row headers. Reserve the alignment
        // gap before the cells, including when the requested width is zero.
        while rows > 0 && ScreenPageMemory.align(rows * word, to: ScreenPageMemory.cellAlignment) + rows * stride > budget {
            rows -= 1
        }
        guard rows > 0 else { return false }
        capacity.cols = columns
        capacity.rows = UInt16(rows)
        return true
    }

    @inline(__always)
    private static func roundSlots(_ count: Int) -> Int {
        guard count > 0 else { return 0 }
        return 1 << (Int.bitWidth - (count - 1).leadingZeroBitCount)
    }

    // ID zero is reserved. Reference tables use 13 entries per 16 slots.
    static func referenceCapacity(for count: Int) -> Int {
        count == 0 ? 0 : ((count + 1) * 16 + 12) / 13
    }

    @inline(__always)
    static func references(_ count: Int, stride: Int, alignment: Int) -> ReferenceLayout {
        guard count > 0 else { return ReferenceLayout() }
        let slots = roundSlots(count)
        let entries = slots * 13 / 16
        let items = ScreenPageMemory.align(slots * 2, to: alignment)
        return ReferenceLayout(cap: entries, table_cap: slots, table_start: 0, items_start: items,
                               total_size: items + entries * stride, table_mask: UInt16(slots - 1))
    }

    @inline(__always)
    static func arena(_ bytes: Int, chunk: Int) -> ChunkLayout {
        // Each bitmap word describes 64 complete chunks.
        let block = 64 * chunk
        let words = (bytes + block - 1) / block
        return ChunkLayout(total_size: words * (8 + block), bitmap_count: words, bitmap_start: 0, chunks_start: words * 8)
    }

    @inline(__always)
    private static func map(slots: Int, stride: Int, alignment: Int) -> CellMapLayout {
        let keys = ScreenPageMemory.align(4 + slots, to: 4)
        let values = ScreenPageMemory.align(keys + slots * 4, to: alignment)
        return CellMapLayout(total_size: ScreenPageMemory.align(values + slots * stride, to: max(4, alignment)),
                             keys: keys, values: values, capacity: UInt32(slots))
    }
}
