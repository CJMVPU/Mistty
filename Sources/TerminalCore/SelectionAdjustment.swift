// Keyboard selection always moves the dragged endpoint, including for a
// backwards selection. Only text-aware movements borrow page contents.
nonisolated extension ScreenContentRows {
    enum Adjustment: UInt8 { case left, right, up, down, home, end, pageUp, pageDown, lineStart, lineEnd }

    mutating func adjust(_ end: inout PagePosition, _ action: Adjustment, chain: ScreenPageChain, height: UInt16) {
        var next = end
        switch action {
        case .left, .right:
            if let found = nextText(after: end, forward: action == .right) { end = found }
        case .up:
            if next.moveRows(1, dimensions: dimensions, forward: false) == 0 { end = next } else { end.x = 0 }
        case .down:
            while next.moveRows(1, dimensions: dimensions, forward: true) == 0 {
                if row(next).hasText { end = next; return }
            }
            end.x = UInt16(PageDimensions(end.node!, offset: dimensions).columns - 1)
        case .home, .pageUp:
            if action == .pageUp && next.moveRows(UInt(height), dimensions: dimensions, forward: false) == 0 {
                end = next
            } else {
                end = PagePosition(node: chain.first, y: 0, x: 0, garbage: false)
            }
        case .end, .pageDown:
            if action == .pageDown && next.moveRows(UInt(height), dimensions: dimensions, forward: true) == 0 {
                end = next
            } else if let found = lastWrittenRow(chain.last!) {
                end = found
            }
        case .lineStart: end.x = 0
        case .lineEnd: end.x = UInt16(PageDimensions(end.node!, offset: dimensions).columns - 1)
        }
    }

    private mutating func nextText(after original: PagePosition, forward: Bool) -> PagePosition? {
        var position = original
        position.garbage = false
        var index = Int(position.x) + (forward ? 1 : -1)
        while true {
            let data = row(position)
            while index >= 0 && index < data.count {
                if ContentRow.scalar(data.cells[index]) != 0 {
                    position.x = UInt16(index)
                    return position
                }
                index += forward ? 1 : -1
            }
            guard position.moveRows(1, dimensions: dimensions, forward: forward) == 0 else { return nil }
            index = forward ? 0 : Int(PageDimensions(position.node!, offset: dimensions).columns) - 1
        }
    }

    private mutating func lastWrittenRow(_ tail: PageChain.Page) -> PagePosition? {
        let size = PageDimensions(tail, offset: dimensions)
        var position = PagePosition(node: tail, y: UInt16(size.rows - 1), x: 0, garbage: false)
        repeat {
            let data = row(position)
            if data.hasText {
                position.x = UInt16(data.count - 1)
                return position
            }
        } while position.moveRows(1, dimensions: dimensions, forward: false) == 0
        return nil
    }
}

nonisolated extension TerminalGrid {
    /// Adjust the dragged endpoint even if it precedes the anchor. Scroll only
    /// when it leaves the viewport, keeping the nearest edge in view.
    func adjustSelection(_ action: ScreenContentRows.Adjustment) -> Bool {
        let view = textView()
        guard let end = view.selection.end else { return false }
        var target = end.pointee.coordinates
        let state = view.grid.pointee
        var rows = ScreenContentRows(reader: view.pages.reader)
        rows.adjust(&target, action, chain: state.pages, height: state.rows)
        end.pointee.coordinates = target
        let dimensions = view.pages.reader.pointee.dimensions
        let distance = SurfaceTextRead(view: view).viewport.rowDistance(to: target, dimensions: dimensions)
        if distance < 0 || distance >= Int(state.rows) {
            if distance >= Int(state.rows) {
                _ = target.moveRows(UInt(state.rows - 1), dimensions: dimensions, forward: false)
            }
            view.grid.navigate(.pin, amount: 0, target: target, reader: view.pages.reader)
            view.images_dirty.pointee = true
        }
        activeStorage.dirty.pointee |= 1
        return true
    }
}
