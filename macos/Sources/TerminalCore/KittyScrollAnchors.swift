// A marginless scroll already follows the content through PageList tracking.
// With margins, decide the final position before the row operation moves pins.
nonisolated extension KittyScrollRegion {
    func plan(_ anchor: inout KittyScrollAnchor) {
        anchor.action = .restore
        let row = Int64(anchor.y)
        guard row >= top, row <= bottom, anchor.x >= left else { return }
        let grid = anchor.sizing.grid.cols > 0 && anchor.sizing.grid.rows > 0
            ? anchor.sizing.grid : KittyPlacementGeometry.layout(anchor.sizing, image: anchor.image, cell: cell).grid
        let height = Int64(grid.rows)
        let rightEdge = min(Int64(anchor.x) + Int64(grid.cols) - 1, Int64(columns) - 1)
        guard height > 0, grid.cols > 0, row + height - 1 <= bottom,
              rightEdge <= right else { return }

        // A scroll at least the height of the region removes every contained
        // placement. Handling it directly also keeps arbitrary deltas in range.
        let span = Int64(bottom) - Int64(top) + 1
        guard delta > -span, delta < span else { anchor.action = .remove; return }
        let moved = row + delta
        let cutTop = Int64(top) - moved
        let cutBottom = moved + height - 1 - Int64(bottom)
        if max(cutTop, cutBottom) >= height {
            anchor.action = .remove
        } else {
            let count = max(cutTop, cutBottom)
            if count > 0 {
                let visible = KittyPlacementGeometry.clip(&anchor.sizing, image: anchor.image, cell: cell,
                                                          count: UInt32(count), span: grid.rows, top: cutTop > 0)
                guard visible else { anchor.action = .remove; return }
                anchor.action = .clipped
            }
            anchor.y = UInt32(max(Int64(top), moved))
        }
    }
}

nonisolated extension KittyPlacements {
    // Only inspect live pinned records. Removing a physical slot keeps the rest
    // of this traversal stable, including records from a different image.
    private func visitPins(_ body: (Int, UnsafeMutablePointer<TrackedPinSlot>, PagePosition) -> Void) {
        let table = access.table.pointee
        for slot in 0..<table.capacity where table.slots[slot] >= 0x80 {
            guard let pin = table.values[slot].trackedPin else { continue }
            let value = pin.pointee
            body(slot, pin, .init(node: value.node!.assumingMemoryBound(to: ScreenPageLinks.self),
                                  y: value.y, x: value.x, garbage: value.garbage))
        }
    }

    func scroll(region: KittyScrollRegion, origin: PagePosition, dimensions: Int, inPlace: Bool,
                save: (UnsafeMutablePointer<TrackedPinSlot>, UInt32) -> Void) {
        let table = access.table.pointee
        let images = access.images.pointee
        var mutated = false
        visitPins { slot, pin, position in
            guard !position.garbage, let row = UInt32(exactly: origin.rowDistance(to: position, dimensions: dimensions)),
                  !inPlace || (row >= region.top && row <= region.bottom) else { return }
            let index = images.index(of: table.keys[slot].image)
            guard index >= 0 else { save(pin, row); return }
            let image = images.records[index]
            var anchor = KittyScrollAnchor(sizing: table.values[slot].sizing,
                                          image: .init(width: image.width, height: image.height),
                                          y: row, x: position.x, action: .restore)
            region.plan(&anchor)
            if anchor.action == .remove {
                remove(at: slot)
                mutated = true
                return
            }
            if anchor.action == .clipped {
                let source = anchor.sizing.source
                table.values[slot].source_x = source.x
                table.values[slot].source_y = source.y
                table.values[slot].source_width = source.width
                table.values[slot].source_height = source.height
                table.values[slot].rows = anchor.sizing.grid.rows
                mutated = true
            }
            save(pin, anchor.y)
        }
        if mutated {
            orphans()
            changed()
        }
    }

    func eraseHistory(origin: PagePosition, through boundary: PagePosition?, dimensions: Int, historyRows: Int) {
        let last = boundary.map { origin.rowDistance(to: $0, dimensions: dimensions) } ?? historyRows - 1
        guard last >= 0 else { return }
        let before = access.table.pointee.count
        visitPins { slot, _, position in
            let row = origin.rowDistance(to: position, dimensions: dimensions)
            if row >= 0 && row <= last { remove(at: slot) }
        }
        if access.table.pointee.count != before {
            orphans()
            changed()
        }
    }
}

nonisolated extension TerminalScrollImages {
    private func origin(_ height: UInt16) -> PagePosition {
        PagePosition.locate(edge: tail.pointee!, distance: UInt(height), fromEnd: true, dimensions: dimensions)!
    }

    func withScroll(active: ActiveScreenCursor, grid: CursorGrid, region: CursorRegion, delta: Int32, history: Bool, _ body: () -> Bool) -> Bool {
        // On a marginless scroll, tracked pins already move with their content.
        if region.top == 0 && region.bottom == grid.rows - 1 && region.left == 0 && region.right == grid.columns - 1 {
            return body()
        }
        let bounds = KittyScrollRegion(delta: Int64(delta), cell: cell, top: region.top, bottom: region.bottom,
                                      left: region.left, right: region.right, columns: grid.columns)
        var saved = KittyScrollRestores(active: active)
        KittyPlacements(access: placements).scroll(region: bounds, origin: origin(grid.rows), dimensions: dimensions, inPlace: !history) { pin, row in
            saved.append(pin, row: row)
        }
        defer {
            // A failed multi-row scroll can already have moved the active
            // window. Resolve the surviving pins against the current tail.
            if saved.count != 0 { saved.apply(origin: origin(grid.rows), dimensions: dimensions, columns: grid.columns) }
            saved.release()
        }
        return body()
    }
}

// Pins only survive this scroll transaction. Allocation failure skips the
// affected restore without losing the entries collected so far.
private nonisolated struct KittyScrollRestores {
    struct Entry {
        let pin: UnsafeMutablePointer<TrackedPinSlot>
        let y: UInt32
        let x: UInt16
    }

    private let memory: ScreenMemory
    private var items: UnsafeMutablePointer<Entry>?
    private(set) var count = 0
    private var capacity = 0

    init(active: ActiveScreenCursor) { memory = ScreenMemory(cursor: active.cursor) }

    mutating func append(_ pin: UnsafeMutablePointer<TrackedPinSlot>, row: UInt32) {
        if count == capacity {
            let next = max(8, capacity * 2)
            guard let buffer = memory.allocate(next * MemoryLayout<Entry>.stride) else { return }
            let replacement = buffer.bindMemory(to: Entry.self, capacity: next)
            if let items {
                replacement.moveInitialize(from: items, count: count)
                release()
            }
            items = replacement
            capacity = next
        }
        (items! + count).initialize(to: .init(pin: pin, y: row, x: pin.pointee.x))
        count += 1
    }

    func release() {
        if let items { memory.release(items, capacity * MemoryLayout<Entry>.stride) }
    }

    func apply(origin: PagePosition, dimensions: Int, columns: UInt16) {
        for index in 0..<count {
            let restore = items![index]
            var point = origin
            guard restore.x < columns, point.moveRows(UInt(restore.y), dimensions: dimensions, forward: true) == 0,
                  restore.x < PageDimensions(point.node!, offset: dimensions).columns else { continue }
            point.x = restore.x
            restore.pin.pointee.setPosition(point)
        }
    }
}
