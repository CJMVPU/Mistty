// The original chain outlives the staged chain. Rebinding the writer drops
// every destination pointer and cached ID before writing the next cell.
nonisolated struct ReflowWriter {
    let node: PageChain.Page
    let memory: UnsafeMutableRawPointer
    let rows: UnsafeMutablePointer<UInt16>
    let width: UInt16
    let capacity: UInt16
    var row: UnsafeMutablePointer<UInt64>
    var cell: UnsafeMutablePointer<UInt64>
    var total: Int
    var deferred = 0
    var x: UInt16 = 0
    var y: UInt16 = 0
    var pending = false

    init(node: PageChain.Page, header: UnsafeMutablePointer<PhysicalPageHeader>) {
        self.node = node
        memory = header.pointee.memory.memory
        rows = header.pointer(to: \.size.rows)!
        width = header.pointee.size.cols
        capacity = header.pointee.capacity.rows
        row = (memory + Int(header.pointee.rows)).assumingMemoryBound(to: UInt64.self)
        cell = (memory + Int(UInt32(truncatingIfNeeded: row.pointee))).assumingMemoryBound(to: UInt64.self)
        total = Int(rows.pointee)
    }

    // Used immediately after binding to row zero in a fresh or enlarged page.
    mutating func position(x: UInt16, y: UInt16) {
        row += Int(y)
        let offset = Int(UInt32(truncatingIfNeeded: row.pointee))
        cell = (memory + offset).assumingMemoryBound(to: UInt64.self) + Int(x)
        self.x = x
        self.y = y
    }

    mutating func write(source node: PageChain.Page, grid: UnsafePointer<PageGridResize>, cursor: PinSlot?) -> Bool {
        let pages = grid.pointee.pages
        let header = pages.header(node)
        let input = HistoryPageView(borrowing: header)
        var source = ReflowSource(grid: grid, node: node, cursor: cursor, input: input, capacity: header.pointee.capacity,
                                  destination: .init(borrowing: pages.header(self.node)))
        return withUnsafeMutablePointer(to: &self) { writer in
            ReflowRow.writePage(writer, source: &source)
        }
    }
}

nonisolated struct ReflowSource {
    let grid: UnsafePointer<PageGridResize>
    let node: PageChain.Page
    let cursor: PinSlot?
    let input: HistoryPageView
    let capacity: HistoryCapacity
    let pins: UnsafeBufferPointer<PinSlot?>
    let width: UInt16
    let height: UInt16
    var destination: HistoryPageView
    var styles: PageStyleTransfer
    var styleIDs = SIMD8<UInt32>()
    var linkIDs = SIMD8<UInt32>()

    init(grid: UnsafePointer<PageGridResize>, node: PageChain.Page, cursor: PinSlot?, input: HistoryPageView,
         capacity: HistoryCapacity, destination: HistoryPageView) {
        self.grid = grid
        self.node = node
        self.cursor = cursor
        self.input = input
        self.capacity = capacity
        pins = .init(start: grid.pointee.pins.pointee.items, count: grid.pointee.pins.pointee.count)
        width = input.columns.pointee
        height = input.rows.pointee
        self.destination = destination
        var transfer = destination.styles
        transfer.source_items = input.styles.source_items
        styles = .init(transfer)
    }

    mutating func bind(node: PageChain.Page, writer: inout ReflowWriter) {
        let total = writer.total
        let header = grid.pointee.pages.header(node)
        writer = .init(node: node, header: header)
        writer.total = total
        destination = .init(borrowing: header)
        var transfer = destination.styles
        transfer.source_items = input.styles.source_items
        styles = .init(transfer)
        styleIDs = .zero
        linkIDs = .zero
    }
}
