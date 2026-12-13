nonisolated enum SelectionContent: UInt64 { case output, input, prompt }

nonisolated struct ContentRow {
    let cells: UnsafePointer<UInt64>
    let count: Int
    let header: UInt64

    var hasText: Bool { CellWord.hasText(cells, in: 0..<count) }
    var wraps: Bool { header & (1 << 32) != 0 }
    var continuesWrap: Bool { header & (1 << 33) != 0 }
    var continuesPrompt: Bool { (header >> 37) & 3 == 2 }

    static func scalar(_ cell: UInt64) -> UInt32 {
        cell & CellWord.contentTag < 2 ? UInt32(truncatingIfNeeded: cell >> CellWord.contentShift) & 0x1fffff : 0
    }

    static func semantic(_ cell: UInt64) -> SelectionContent { SelectionContent(rawValue: (cell >> 46) & 3)! }
    static func width(_ cell: UInt64) -> UInt64 { (cell & CellWord.wide) >> 42 }
}

// Keep a borrowed mapping only until the scan enters another page.
nonisolated struct ScreenContentRows {
    let reader: UnsafePointer<ScreenPageReader>
    var dimensions: Int { reader.pointee.dimensions }
    private var node: PageChain.Page?
    private var memory: UnsafeRawPointer?
    private var headers: UnsafePointer<UInt64>?
    private var columns = 0

    init(reader: UnsafePointer<ScreenPageReader>) { self.reader = reader }

    mutating func row(_ position: PagePosition) -> ContentRow {
        if node != position.node {
            node = position.node
            let page = reader.pointee.page(node!).pointee
            memory = UnsafeRawPointer(page.memory.memory!)
            headers = page.rowHeaders
            columns = Int(page.size.cols)
        }
        let header = headers![Int(position.y)]
        let cells = (memory! + Int(UInt32(truncatingIfNeeded: header))).assumingMemoryBound(to: UInt64.self)
        return ContentRow(cells: cells, count: columns, header: header)
    }
}
