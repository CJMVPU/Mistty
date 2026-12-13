import OSLog

nonisolated extension TerminalGrid {
    /// Called under the grid lock. Page memory stays borrowed only for this row.
    func visiblePlaceholders(start: PagePosition, emit: (KittyPlaceholderRun, Int) -> Void) {
        var pin = start
        let access = lifetime.pointee
        withUnsafeTemporaryAllocation(of: KittyPlaceholderRun.self, capacity: 32) { runs in
            for y in 0..<Int(geometry.pointee.rows) {
                if y != 0 && pin.moveRows(1, dimensions: access.reader.dimensions, forward: true) != 0 { break }
                let page = access.page(pin.node!).pointee
                let header = page.rowHeaders[Int(pin.y)]
                guard header & EraseRowFlag.placeholder != 0 else { continue }
                let base = page.memory.memory!
                let offset = Int(UInt32(truncatingIfNeeded: header))
                var row = KittyPlaceholderRow(memory: base.assumingMemoryBound(to: UInt8.self),
                    cells: UnsafePointer((base + offset).assumingMemoryBound(to: UInt64.self)),
                    styles: UnsafeRawPointer(base + Int(page.styles.items)), graphemes: page.grapheme_map,
                    column: 0, end: UInt32(page.size.cols))
                while row.column < row.end {
                    let count = KittyPlaceholder.consume(&row, runs: runs) { field, mark, _ in
                        Logger(subsystem: "mistty", category: "renderer").warning("Invalid placeholder mark \(mark) for field \(field)")
                    }
                    for run in runs.prefix(count) { emit(run, y) }
                }
            }
        }
    }
}
