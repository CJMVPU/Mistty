// IND, SU/SD and IL/DL share the live cursor, history and renderer journal.
nonisolated struct TerminalScroll {
    let fields: UnsafePointer<TerminalScrollFields>
    var screen: ActiveScrollFields { fields.pointee.screen }
    var grid: CursorGrid { fields.pointee.grid }
    var region: CursorRegion { fields.pointee.region }
    var revision: UnsafeMutablePointer<UInt64> { fields.pointee.revision }

    enum Operation: UInt8 { case index, wrap, up, down, insert, delete, reverseIndex }

    var active: ActiveScreenCursor { .init(cursor: screen.cursor, access: screen.access) }
    var history: ActiveScreenScroll { .init(borrow: fields.pointer(to: \.screen)!) }

    func run(_ operation: Operation, count: UInt) -> Bool {
        revision.pointee &+= 1
        switch operation {
        case .index, .wrap: return advance(softWrap: operation == .wrap)
        case .reverseIndex:
            if grid.y == region.top && grid.x >= region.left && grid.x <= region.right {
                return run(.down, count: 1)
            }
            screen.cursor.pointee.pending_wrap = 0
            active.vertical(-Int32(TerminalCursor.backward(grid.y, lower: region.top, count: 1)))
            return true
        case .up, .down: return scroll(count: count, up: operation == .up)
        case .insert, .delete:
            shift(from: grid, count: count, down: operation == .insert)
            return true
        }
    }

    func record(top: UInt16, delta: Int32) {
        guard delta != 0 else { return }
        fields.pointee.journal.record(.init(left: region.left, top: top, right: region.right + 1, bottom: region.bottom + 1), rows: delta)
    }

    func adjustingImages(delta: Int32, history: Bool, _ body: () -> Bool) -> Bool {
        guard let images = fields.pointee.images else { return body() }
        return images.pointee.withScroll(active: active, grid: grid, region: region, delta: delta, history: history, body)
    }

    private func shift(from location: CursorGrid, count: UInt, down: Bool) {
        let moved = Int32(screen.shift(grid: location, region: region, count: count, down: down))
        record(top: location.y, delta: down ? moved : -moved)
    }

    func scroll(count: UInt, up: Bool) -> Bool {
        let pen = screen.cursor!
        let oldWrap = pen.pointee.pending_wrap
        let fullWidth = region.left == 0 && region.right == grid.columns - 1
        let appendHistory = up && fullWidth && region.top == 0 && (!screen.no_history || region.bottom == grid.rows - 1)
        let height = UInt(region.bottom) - UInt(region.top) + 1
        let adjusted = min(count, height)
        defer {
            active.position(x: grid.x, y: grid.y)
            pen.pointee.pending_wrap = oldWrap
        }
        return adjustingImages(delta: up ? -Int32(adjusted) : Int32(adjusted), history: appendHistory) {
            if appendHistory {
                active.position(x: 0, y: region.bottom)
                screen.images_dirty.pointee = true
                for _ in 0..<adjusted {
                    guard history.run(.above, limit: 0) else { return false }
                }
                record(top: region.top, delta: -Int32(adjusted))
            } else {
                active.position(x: region.left, y: region.top)
                revision.pointee &+= 1
                var location = grid
                location.x = region.left
                location.y = region.top
                shift(from: location, count: count, down: !up)
            }
            return true
        }
    }
}
