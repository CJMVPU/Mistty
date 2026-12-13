// Cursor edits borrow the live screen. Crossing a page for the other half of
// a wrapped glyph resolves that page through the regular residency accessor.
nonisolated struct ScreenEditRow {
    let memory: UnsafeMutableRawPointer
    let header: UnsafeMutablePointer<UInt64>
    let range: ScreenEraseRange

    init(page: ScalarPage, row: UnsafeMutablePointer<UInt64>, blank: UInt64) {
        memory = page.base
        header = row
        range = page.eraseRange(blank: blank, rows: 1, left: 0, end: page.header.pointee.size.cols)
    }
}

nonisolated extension ActiveScreenCursor {
    func withEditNeighbor(forward: Bool, _ body: (ScreenEditRow) -> Void) {
        var adjacent = pin
        guard adjacent.moveRows(1, dimensions: dimensions, forward: forward) == 0 else { return }
        let page = ScalarPage(self.page(adjacent))
        let rows = (page.base + Int(page.header.pointee.rows)).assumingMemoryBound(to: UInt64.self)
        body(.init(page: page, row: rows + Int(adjacent.y), blank: blankCell))
    }

    func editLine(_ operation: UInt8, count: UInt, left: UInt16, right: UInt16, protected: Bool) -> UInt64 {
        let current = ScreenEditRow(page: ScalarPage(page(pin)), row: cursor.pointee.page_row, blank: blankCell)
        var line = ScreenLineEdit(current: current, cursor: Int(cursor.pointee.x), left: Int(left), right: Int(right),
                                  pendingWrap: cursor.pointer(to: \.pending_wrap)!, protected: protected, active: self)
        return line.apply(operation, count: Int(UInt16(clamping: count)))
    }
}

nonisolated extension TerminalEditView {
    func apply(_ request: VTEdit) {
        let active = ActiveScreenCursor(cursor: cursor, access: access)
        let region = geometry.pointee.scrolling_region
        switch request.kind {
        case .move:
            active.move(.init(rawValue: request.operation)!, geometry: geometry, modes: modes, first: request.first, second: request.second)
        case .line:
            terminal_revision.pointee &+= 1
            let selective = TerminalCharacterProtection(rawValue: protection.pointee)!.respects(request.second != 0)
            screen_revision.pointee &+= active.editLine(request.operation, count: request.first, left: region.left,
                                                         right: region.right, protected: selective)
        case .protection:
            let mode = TerminalCharacterProtection(rawValue: request.operation)!
            protection.pointee = mode.set(previous: protection.pointee, writing: cursor.pointer(to: \.protected_cell)!)
        case .tabMove:
            ActiveScreenCursor.tab(cursor, stops: stops, region: region, origin: modes & TerminalMode.origin.mask != 0,
                                   forward: request.operation != 0, count: UInt16(clamping: request.first))
        case .tabSet, .tabReset:
            let tabs = TerminalTabStops(bytes: .init(start: stops, count: stop_bytes))
            if request.kind == .tabSet {
                tabs.set(Int(cursor.pointee.x), enabled: request.operation != 0)
            } else {
                tabs.reset(columns: Int(geometry.pointee.cols), interval: request.operation != 0 ? Int(interval) : 0)
            }
        }
    }
}
