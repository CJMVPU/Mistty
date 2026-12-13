import Darwin

nonisolated extension HistoryCapacity {
    // An empty store starts with one 64-bit bitmap per arena. Grapheme
    // chunks hold four scalars and string chunks hold 32 bytes.
    static var empty: Self {
        .init(cols: 0, rows: 0, styles: 16, hyperlink_bytes: UInt16(4 * MemoryLayout<PhysicalHyperlinkItem>.stride),
              grapheme_bytes: 64 * 16, string_bytes: 64 * 32)
    }

    static var standard: Self {
        var value = empty
        value.cols = 215
        value.rows = 215
        value.styles = 128
        value.grapheme_bytes = 8192
        return value
    }
}

/// The header describes one relocatable image. A fresh or pooled mapping is
/// already zeroed, so binding the header only commits the physical row headers.
nonisolated enum ScreenPageHeader {
    static let poolBytes = layout(.standard).total_size

    static let poolTag: UInt8 = 240 // VM_MEMORY_APPLICATION_SPECIFIC_1

    static func history(for record: UnsafeMutablePointer<ScreenRecord>) -> HistoryRowEdit {
        let nodes = HistoryPoolBinding(owner: record.pointer(to: \.pages.pool.nodes.owner),
                                       item_size: MemoryLayout<HistoryNodeRecord>.stride,
                                       item_alignment: MemoryLayout<HistoryNodeRecord>.alignment)
        let buffers = HistoryPoolBinding(owner: record.pointer(to: \.pages.pool.pages.owner),
                                         item_size: poolBytes, item_alignment: ScreenPageMemory.pageSize)
        let layout = HistoryNodeLayout(mapping_offset: MemoryLayout<HistoryNodeRecord>.offset(of: \.header.memory)!,
                                        residency_offset: MemoryLayout<HistoryNodeRecord>.offset(of: \.cold)!,
                                        ownership_offset: MemoryLayout<HistoryNodeRecord>.offset(of: \.owned)!, pool_bytes: poolBytes)
        let tag = record.pointee.pages.pool.vm_tag
        #if DEBUG || CGHOSTTY_DEBUG_RESOURCES
        let clear = true
        #else
        let clear = tag == 0
        #endif
        let pools = HistoryPagePools(nodes: nodes, buffers: buffers, vm_tag: tag, vm_advice: tag != 0, clear_fresh: clear)
        let storage = HistoryNodeStorage(pools: pools, layout: layout, advise: tag != 0)
        return .init(grid: record.pointer(to: \.pages.grid), storage: storage, maximum_page_bytes: Int(UInt32.max))
    }

    static func layout(_ capacity: HistoryCapacity) -> PhysicalPageLayout {
        let shape = PageStoreLayout(capacity)
        let regions = shape.regions
        let stores = shape.stores
        var header = PhysicalPageHeader()
        header.capacity = capacity
        // Byte-size queries also accept impossible pages. No offset may be
        // narrowed or bound for one of those requests.
        guard regions.total <= UInt32.max else { return .init(total_size: regions.total, initial: header) }
        header.size = .init(cols: capacity.cols, rows: capacity.rows)
        header.cells = UInt32(regions.cells)
        header.string_alloc = arena(regions.strings, stores.strings)
        header.grapheme_alloc = arena(regions.grapheme_allocator, stores.grapheme_allocator)
        header.grapheme_map = map(regions.grapheme_map, stores.grapheme_map)
        header.hyperlink_map = map(regions.hyperlink_map, stores.hyperlink_map)
        header.styles.ledger.next_id = 1
        header.styles.layout = stores.styles
        header.styles.table = UInt32(regions.styles + stores.styles.table_start)
        header.styles.items = UInt32(regions.styles + stores.styles.items_start)
        header.hyperlink_set.ledger.next_id = 1
        header.hyperlink_set.layout = stores.hyperlinks
        header.hyperlink_set.table = UInt32(regions.hyperlinks + stores.hyperlinks.table_start)
        header.hyperlink_set.items = UInt32(regions.hyperlinks + stores.hyperlinks.items_start)
        return .init(total_size: regions.total, initial: header)
    }

    static func create(at page: UnsafeMutablePointer<PhysicalPageHeader>, capacity: HistoryCapacity) -> Int32 {
        let shape = layout(capacity)
        guard shape.total_size <= UInt32.max else { return ENOMEM }
        guard let memory = allocate(bytes: shape.total_size) else { return errno }
        initialize(at: page, memory: memory, layout: shape)
        return 0
    }

    static func initialize(at page: UnsafeMutablePointer<PhysicalPageHeader>, memory: UnsafeMutableRawPointer,
                           layout: PhysicalPageLayout, baseOffset: Int = 0) {
        let start = memory + baseOffset
        page.pointee = layout.initial
        page.pointee.memory = .init(memory: start, length: layout.total_size)
        if baseOffset != 0 { rebase(&page.pointee, by: UInt32(baseOffset)) }
        let header = page.pointee
        assert(header.size.cols > 0 && header.size.rows > 0)
        ScreenPageMemory.initializeRows(start.assumingMemoryBound(to: UInt64.self), count: header.size.rows,
                                        columns: header.size.cols, cells: header.cells)
    }

    /// Standalone and pool-owned mappings start at zero. An embedded borrowed
    /// buffer retains offsets relative to its enclosing allocation.
    private static func rebase(_ header: inout PhysicalPageHeader, by offset: UInt32) {
        header.rows += offset
        header.cells += offset
        header.string_alloc.bitmap += offset
        header.string_alloc.chunks += offset
        header.grapheme_alloc.bitmap += offset
        header.grapheme_alloc.chunks += offset
        header.grapheme_map.metadata += offset
        header.grapheme_map.keys += offset
        header.grapheme_map.values += offset
        header.hyperlink_map.metadata += offset
        header.hyperlink_map.keys += offset
        header.hyperlink_map.values += offset
        header.styles.table += offset
        header.styles.items += offset
        header.hyperlink_set.table += offset
        header.hyperlink_set.items += offset
    }

    /// A nonzero tag identifies an entire private VM allocation owned by the
    /// history pool. Darwin atomically replaces it on successful MAP_FIXED.
    /// Other callers may borrow storage from a larger allocation.
    static func clear(_ memory: UnsafeMutableRawPointer, bytes: Int, vmTag: UInt8 = 0) {
        let pageSize = ScreenPageMemory.pageSize
        if bytes >= pageSize && bytes.isMultiple(of: pageSize) && UInt(bitPattern: memory).isMultiple(of: UInt(pageSize)) {
            if vmTag != 0 {
                let descriptor = Int32(bitPattern: UInt32(vmTag) << 24)
                if mmap(memory, bytes, PROT_READ | PROT_WRITE, MAP_FIXED | MAP_PRIVATE | MAP_ANON, descriptor, 0) == memory {
                    return
                }
            }
            if madvise(memory, bytes, MADV_ZERO) == 0 { return }
        }
        memset(memory, 0, bytes)
    }

    static func reset(_ page: UnsafeMutablePointer<PhysicalPageHeader>) {
        let memory = page.pointee.memory
        let shape = layout(page.pointee.capacity)
        clear(memory.memory, bytes: memory.length)
        initialize(at: page, memory: memory.memory, layout: shape)
    }

    static func clone(_ source: UnsafePointer<PhysicalPageHeader>, to destination: UnsafeMutablePointer<PhysicalPageHeader>,
                      borrowing buffer: UnsafeMutableRawPointer?) -> Int32 {
        let original = source.pointee.memory
        guard let memory = buffer ?? allocate(bytes: original.length) else { return errno }
        memcpy(memory, original.memory, original.length)
        destination.pointee = source.pointee
        destination.pointee.memory.memory = memory
        return 0
    }

    static func destroy(_ page: UnsafePointer<PhysicalPageHeader>) {
        let memory = page.pointee.memory
        ScreenPageMemory.unmap(memory.memory, bytes: memory.length)
    }

    private static func allocate(bytes: Int) -> UnsafeMutableRawPointer? {
        ScreenPageMemory.map(bytes: bytes, alignment: ScreenPageMemory.pageSize, tag: 0)
    }

    private static func arena(_ start: Int, _ layout: ChunkLayout) -> PhysicalPageArena {
        PhysicalPageArena(bitmap_count: layout.bitmap_count, search_start: 0,
                          bitmap: UInt32(start + layout.bitmap_start), chunks: UInt32(start + layout.chunks_start))
    }

    private static func map(_ start: Int, _ layout: CellMapLayout) -> PageCellMapLayout {
        PageCellMapLayout(metadata: UInt32(start + 4), keys: UInt32(start + layout.keys),
                          values: UInt32(start + layout.values), capacity: layout.capacity)
    }
}

nonisolated extension PhysicalPageLayout {
    var capacity: HistoryCapacity { initial.capacity }
}
