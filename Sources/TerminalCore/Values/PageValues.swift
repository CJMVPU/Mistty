nonisolated public struct PageCellMapLayout {
    var metadata: UInt32 = 0
    var keys: UInt32 = 0
    var values: UInt32 = 0
    var capacity: UInt32 = 0
}

nonisolated public struct HistoryBlockAllocator {
    var context: UnsafeMutableRawPointer! = nil
    var vtable: UnsafeRawPointer! = nil
}

nonisolated public struct PageHyperlinkStorage {
    var map: PageCellMapLayout = .init()
    var first_reference: UnsafeMutablePointer<UInt16>! = nil
    var ledger: UnsafeMutablePointer<PageReferenceLedger>! = nil
    var stride: Int = 0
}

nonisolated public struct PhysicalHyperlinkEntry {
    var id_payload: UInt64 = 0
    var id_offset: UInt32 = 0
    var reserved: InlineArray<4, UInt8> = .init(repeating: 0)
    var id_tag: UInt8 = 0
    var reserved_tag: InlineArray<7, UInt8> = .init(repeating: 0)
    var uri_length: Int = 0
    var uri_offset: UInt32 = 0
    var reserved_uri: UInt32 = 0
}

nonisolated public struct PhysicalHyperlinkItem {
    var value: PhysicalHyperlinkEntry = .init()
    var metadata: PageReferenceItem = .init()
}

nonisolated public struct HistoryPoolBinding {
    var owner: UnsafeMutablePointer<UnsafeMutableRawPointer?>! = nil
    var item_size: Int = 0
    var item_alignment: Int = 0
}

nonisolated public struct HistoryPagePools {
    var nodes: HistoryPoolBinding = .init()
    var buffers: HistoryPoolBinding = .init()
    var vm_tag: UInt8 = 0
    var vm_advice: Bool = false
    var clear_fresh: Bool = false
}

nonisolated public struct HistoryCompressedBlock {
    var encoded: UnsafeMutableRawPointer! = nil
    var length: Int = 0
    var allocator: HistoryBlockAllocator = .init()
}

nonisolated public struct HistoryRawMapping {
    var memory: UnsafeMutableRawPointer! = nil
    var length: Int = 0
}

nonisolated public struct HistoryNodeLayout {
    var mapping_offset: Int = 0
    var residency_offset: Int = 0
    var ownership_offset: Int = 0
    var pool_bytes: Int = 0
}

nonisolated public struct HistoryMemoryStats {
    var resident_pages: Int = 0
    var compressed_pages: Int = 0
    var raw_bytes: Int = 0
    var resident_raw_bytes: Int = 0
    var decommitted_raw_bytes: Int = 0
    var resident_backing_bytes: Int = 0
    var encoded_bytes: Int = 0
}

nonisolated public struct HistoryNodeStorage {
    var pools: HistoryPagePools = .init()
    var layout: HistoryNodeLayout = .init()
    var advise: Bool = false
}

nonisolated public struct HistoryCompression {
    var pools: HistoryPagePools = .init()
    var allocator: HistoryBlockAllocator = .init()
    var layout: HistoryNodeLayout = .init()
    var simulate_reclaim: Bool = false
    var allow_discard: (@convention(c) () -> Bool)! = nil
}

nonisolated public struct ReferenceLayout {
    var cap: Int = 0
    var table_cap: Int = 0
    var table_start: Int = 0
    var items_start: Int = 0
    var total_size: Int = 0
    var table_mask: UInt16 = 0
}

nonisolated public struct ChunkLayout {
    var total_size: Int = 0
    var bitmap_count: Int = 0
    var bitmap_start: Int = 0
    var chunks_start: Int = 0
}

nonisolated public struct CellMapLayout {
    var total_size: Int = 0
    var keys: Int = 0
    var values: Int = 0
    var capacity: UInt32 = 0
}

nonisolated public struct ScreenPageStores {
    var styles: ReferenceLayout = .init()
    var grapheme_allocator: ChunkLayout = .init()
    var grapheme_map: CellMapLayout = .init()
    var strings: ChunkLayout = .init()
    var hyperlinks: ReferenceLayout = .init()
    var hyperlink_map: CellMapLayout = .init()
}

nonisolated public struct ScreenPageLayout {
    var row_bytes: Int = 0
    var cells: Int = 0
    var cell_bytes: Int = 0
    var styles: Int = 0
    var grapheme_allocator: Int = 0
    var grapheme_map: Int = 0
    var strings: Int = 0
    var hyperlinks: Int = 0
    var hyperlink_map: Int = 0
    var total: Int = 0
}

nonisolated public struct PagePosition {
    var node: UnsafeMutablePointer<ScreenPageLinks>! = nil
    var y: UInt16 = 0
    var x: UInt16 = 0
    var garbage: Bool = false
}

nonisolated public struct LinkViewport {
    var pins: UnsafePointer<PagePosition>! = nil
    var count: Int = 0
    var columns: UInt16 = 0
}

nonisolated public struct ScreenPageChunk {
    var node: UnsafeMutablePointer<ScreenPageLinks>! = nil
    var start: UInt16 = 0
    var end: UInt16 = 0
}

nonisolated public struct TrackedPinSlot {
    var node: UnsafeMutableRawPointer! = nil
    var y: UInt16 = 0
    var x: UInt16 = 0
    var garbage: Bool = false
    var index: Int = 0
}

nonisolated public struct TrackedPinStorage {
    var slabs: UnsafeMutableRawPointer! = nil
    var available: UnsafeMutablePointer<TrackedPinSlot>! = nil
    var items: UnsafeMutablePointer<UnsafeMutablePointer<TrackedPinSlot>?>! = nil
    var count: Int = 0
    var capacity: Int = 0
}

nonisolated public struct HistoryCapacity {
    var cols: UInt16 = 0
    var rows: UInt16 = 0
    var styles: UInt16 = 0
    var hyperlink_bytes: UInt16 = 0
    var grapheme_bytes: UInt32 = 0
    var string_bytes: UInt32 = 0
}

nonisolated public struct PhysicalPageArena {
    var bitmap_count: Int = 0
    var search_start: Int = 0
    var bitmap: UInt32 = 0
    var chunks: UInt32 = 0
}

nonisolated public struct PhysicalStyles {
    var ledger: PageReferenceLedger = .init()
    var layout: ReferenceLayout = .init()
    var table: UInt32 = 0
    var items: UInt32 = 0
}

nonisolated public struct PhysicalLinksContext {
    var page: UnsafeMutableRawPointer! = nil
    var src_page: UnsafeRawPointer! = nil
}

nonisolated public struct PhysicalLinks {
    var ledger: PageReferenceLedger = .init()
    var layout: ReferenceLayout = .init()
    var context: PhysicalLinksContext = .init()
    var table: UInt32 = 0
    var items: UInt32 = 0
}

nonisolated public struct CellExtent {
    var cols: UInt16 = 0
    var rows: UInt16 = 0
}

nonisolated public struct PhysicalPageHeader {
    var memory: HistoryRawMapping = .init()
    var string_alloc: PhysicalPageArena = .init()
    var grapheme_alloc: PhysicalPageArena = .init()
    var styles: PhysicalStyles = .init()
    var hyperlink_set: PhysicalLinks = .init()
    var pause_integrity_checks: Int = 0
    var rows: UInt32 = 0
    var cells: UInt32 = 0
    var grapheme_map: PageCellMapLayout = .init()
    var hyperlink_map: PageCellMapLayout = .init()
    var capacity: HistoryCapacity = .init()
    var size: CellExtent = .init()
    var dirty: Bool = false
}

nonisolated public struct HistoryNodeRecord {
    var links: ScreenPageLinks = .init()
    var cold: HistoryCompressedBlock = .init()
    var header: PhysicalPageHeader = .init()
    var owned: UInt8 = 0
}

nonisolated public struct HistoryOptionalWord {
    var value: Int = 0
    var valid: Bool = false
}

nonisolated public struct HistoryScan {
    var flags: UInt8 = 0
    var activity_serial: UInt64 = 0
    var last_serial: HistoryOptionalWord = .init()
    var next_serial: UInt64 = 0
}

nonisolated public struct HistoryBound {
    var explicit_limit: Int = 0
    var min: Int = 0
}

nonisolated public struct HistoryLimits {
    var bytes: HistoryBound = .init()
    var lines: HistoryBound = .init()
}

nonisolated public struct HistoryClone {
    var source: UnsafePointer<ScreenGridStorage>! = nil
    var remap: UnsafeMutableRawPointer! = nil
    var record: ((UnsafeMutableRawPointer?, UnsafeMutablePointer<TrackedPinSlot>?, UnsafeMutablePointer<TrackedPinSlot>?) -> Bool)! = nil
}

nonisolated public struct HistoryRowEdit {
    var grid: UnsafeMutablePointer<ScreenGridStorage>! = nil
    var storage: HistoryNodeStorage = .init()
    var maximum_page_bytes: Int = 0
}

nonisolated public struct PhysicalPageLayout {
    var total_size: Int = 0
    var initial: PhysicalPageHeader = .init()
}

nonisolated public struct HistoryPageView {
    var memory: UnsafeMutableRawPointer! = nil
    var headers: UnsafeMutablePointer<UInt64>! = nil
    var columns: UnsafeMutablePointer<UInt16>! = nil
    var rows: UnsafeMutablePointer<UInt16>! = nil
    var dirty: UnsafeMutablePointer<Bool>! = nil
    var range: ScreenEraseRange = .init()
    var styles: StyleTransfer = .init()
    var links: PageHyperlinkInternerStorage = .init()
}

nonisolated public struct PageGridResize {
    var history: HistoryRowEdit = .init()
    var allocator: UnsafeRawPointer! = nil
    var cursor_pin: UnsafeMutablePointer<TrackedPinSlot>! = nil
    var width: UInt16 = 0
    var rows: UInt16 = 0
    var cursor_x: UInt16 = 0
    var cursor_y: UInt16 = 0
    var reflow: Bool = false
    var has_cursor: Bool = false
    var pull_scrollback: Bool = false
    var reader: UnsafePointer<ScreenPageReader>! = nil
    var metrics: UnsafeMutablePointer<ReflowMetrics>! = nil
    var report_reflow: (@convention(c) (UInt8) -> Void)! = nil
    var allow_discard: (@convention(c) () -> Bool)! = nil
}

nonisolated public struct HistoryEditDescriptor {
    var grid: UnsafeMutablePointer<ScreenGridStorage>! = nil
    var source: UnsafeMutablePointer<ScreenPageLinks>! = nil
    var storage: HistoryNodeStorage = .init()
    var result: UnsafeMutablePointer<ScreenPageLinks>! = nil
    var maximum_page_bytes: Int = 0
}
