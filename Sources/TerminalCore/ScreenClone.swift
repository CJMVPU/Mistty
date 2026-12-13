// Reconstruct the cursor and selection on the new screen. Remapped slots
// belong to the cloned registry. Positions synthesized here are published
// together, after every required allocation has succeeded.
nonisolated struct ScreenCloneTransaction {
    let view: ScreenClone

    func restore(_ output: inout ScreenClonePins) -> Bool {
        var result = output
        var newCursor: PinSlot?
        if let cursor = result.cursor, let active = view.active {
            let row = active.pointee.rowDistance(to: position(cursor), dimensions: view.dimensions)
            if row >= 0 {
                result.x = cursor.pointee.x
                result.y = UInt16(row)
            } else {
                result.cursor = nil
            }
        }
        if result.cursor == nil {
            guard let replacement = create(page: view.first, row: 0, column: 0) else { return false }
            newCursor = replacement
            result.cursor = replacement
            result.x = 0
            result.y = 0
        }
        guard restoreSelection(&result) else {
            if let newCursor { TrackedPins.release(view.store, newCursor) }
            return false
        }
        output = result
        return true
    }

    private func restoreSelection(_ result: inout ScreenClonePins) -> Bool {
        guard var start = view.source_start?.pointee, var end = view.source_end?.pointee else { return true }
        if ScreenSelection.isReversed(start, end) {
            swap(&start, &end)
            swap(&result.start, &result.end)
        }
        // With both endpoints outside, retain a selection only when it covers
        // the clone's first row. Compare rows so columns on that row do not
        // affect the decision.
        if result.start == nil && result.end == nil {
            guard let top = view.source_top?.pointee, ScreenSelection.compareRows(start, top) <= 0,
                  ScreenSelection.compareRows(end, top) >= 0 else { return true }
        }
        var newStart: PinSlot?
        if result.start == nil {
            let right = UInt16(PageDimensions(view.first, offset: view.dimensions).columns - 1)
            let column = view.rectangle ? min(start.x, right) : 0
            guard let slot = create(page: view.first, row: 0, column: column) else { return false }
            newStart = slot
            result.start = slot
        }
        if result.end == nil {
            let size = PageDimensions(view.last, offset: view.dimensions)
            let right = UInt16(size.columns - 1)
            let column = view.rectangle ? min(end.x, right) : right
            guard let slot = create(page: view.last, row: UInt16(size.rows - 1), column: column) else {
                if let newStart { TrackedPins.release(view.store, newStart) }
                return false
            }
            result.end = slot
        }
        return true
    }

    private func position(_ slot: PinSlot) -> PagePosition {
        let pin = slot.pointee
        return .init(node: pin.node!.assumingMemoryBound(to: ScreenPageLinks.self), y: pin.y, x: pin.x, garbage: pin.garbage)
    }

    private func create(page: PageChain.Page, row: UInt16, column: UInt16) -> PinSlot? {
        let context = UnsafeMutableRawPointer(mutating: view.allocator!)
        guard let slot = TrackedPins.create(view.store, context) else { return nil }
        slot.pointee.node = UnsafeMutableRawPointer(page)
        slot.pointee.y = row
        slot.pointee.x = column
        slot.pointee.garbage = false
        return slot
    }
}
