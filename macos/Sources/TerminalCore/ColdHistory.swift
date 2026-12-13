// Borrowed node handles are valid for one synchronized PageList operation.
// Only serial numbers survive between incremental steps: a released node's
// address can be recycled for an entirely different page.
private nonisolated enum HistoryMode: UInt8 {
    case incremental, drain, full
}

private nonisolated struct ColdPages {
    typealias Node = UnsafeMutablePointer<ScreenPageLinks>
    var current: Node
    let active: Node
    let viewportFirst: Node
    let viewportLast: Node

    // The page containing the first active row can also contain history.
    // Exclude that whole page, and every node intersecting the viewport.
    mutating func next() -> (node: Node, serial: UInt64)? {
        if current == viewportFirst {
            while current != active {
                let visible = current
                current = current.pointee.next!
                if visible == viewportLast { break }
            }
        }
        guard current != active else { return nil }
        let node = current
        current = node.pointee.next!
        return (node, node.pointee.serial)
    }
}

private nonisolated struct HistoryPass {
    var marker: UInt64?
    var nextSerial: UInt64
    var didCompress: Bool
    var verifying: Bool

    private func resume(in pages: ColdPages) -> ColdPages {
        guard let marker else { return pages }
        // A replacement before the previous marker invalidates progress.
        // Rescan without dereferencing a node retained across mutations.
        var cursor = pages
        while let page = cursor.next(), page.serial < nextSerial {
            if page.serial == marker { return cursor }
        }
        return pages
    }

    mutating func run(
        pages: ColdPages, generation: UInt64, drain: Bool, context: UnsafePointer<HistoryCompression>
    ) -> Bool {
        var cursor = resume(in: pages)
        while true {
            nextSerial = generation
            // Inspect up to eight already-compressed candidates, but attempt at
            // most one resident page, including an unsuccessful codec/decommit.
            for _ in 0..<8 {
                guard let page = cursor.next() else { break }
                marker = page.serial
                let result = HistoryPageResidency.compress(.init(page.node), using: context)
                if result == .alreadyCompressed { continue }
                if result == .compressed { didCompress = true }
                break
            }
            if cursor.current != cursor.active {
                // No topology mutation can intervene inside a synchronous
                // drain. Continue at the borrowed node, avoiding a prefix scan.
                if drain { continue }
                return true
            }

            // Search and viewport access can restore pages between steps.
            // Finish only after a verification pass has compressed nothing.
            let needsVerification = !verifying || didCompress
            marker = nil
            nextSerial = 0
            didCompress = false
            verifying = needsVerification
            if !needsVerification || !drain { return needsVerification }
            cursor = pages
        }
    }
}

/// Runs the full or incremental cold-history traversal directly on PageList's
/// linked nodes. Full mode ignores previous progress. Drain mode finishes all
/// bounded steps under the same synchronous borrow. No page contents are copied.
nonisolated func scanColdHistory(_ grid: UnsafeMutablePointer<ScreenGridStorage>, using context: UnsafePointer<HistoryCompression>,
                                 dimensions: Int, mode: UInt8) -> Bool {
    let state = grid.pointee
    let anchor = UnsafeMutableRawPointer(state.viewport_pin!).assumingMemoryBound(to: PagePosition.self)
    let viewport = ScreenViewport(chain: state.pages, anchor: anchor, reader: nil, dimensions: dimensions,
                                  total: state.total_rows, height: Int(state.rows), offset: state.viewport_pin_row_offset.value,
                                  mode: state.viewport, cached: state.viewport_pin_row_offset.valid)
    let firstVisible = viewport.current
    var lastVisible = firstVisible
    let remaining = lastVisible.moveRows(UInt(state.rows - 1), dimensions: dimensions, forward: true)
    precondition(remaining == 0)
    var pages = ColdPages(current: state.pages.first!, active: viewport.active.node!,
                          viewportFirst: firstVisible.node!, viewportLast: lastVisible.node!)
    var scan = state.page_compression
    if mode == HistoryMode.full.rawValue {
        while let page = pages.next() { _ = HistoryPageResidency.compress(.init(page.node), using: context) }
        scan.flags = 0
        scan.last_serial = .init()
        scan.next_serial = 0
        grid.pointee.page_compression = scan
        return false
    }
    var pass = HistoryPass(marker: scan.last_serial.valid ? UInt64(bitPattern: Int64(scan.last_serial.value)) : nil,
                           nextSerial: scan.next_serial, didCompress: scan.flags & 1 != 0, verifying: scan.flags & 2 != 0)
    let pending = pass.run(pages: pages, generation: state.page_serial, drain: mode == HistoryMode.drain.rawValue, context: context)
    scan.last_serial = .init(value: Int(bitPattern: UInt(pass.marker ?? 0)), valid: pass.marker != nil)
    scan.next_serial = pass.nextSerial
    scan.flags = (pass.didCompress ? 1 : 0) | (pass.verifying ? 2 : 0)
    grid.pointee.page_compression = scan
    return pending
}
