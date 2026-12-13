// Page allocation can re-enter a cursor operation. Only a tracked position
// or a saved value may survive the call into the page allocator.
nonisolated extension ActiveScreenCursor {
    enum CapacityStatus: UInt8 { case success, outOfMemory, outOfSpace, graphemeRetryFailed }
    typealias Adjustment = HistoryPageEdit.Dimension
    enum StyleBinding { case crossing, replaced, restoring }

    func adjustPage(_ adjustment: Adjustment, at position: PagePosition) -> CapacityStatus {
        var target = position
        return adjustPage(adjustment, target: &target)
    }

    func adjustPage(_ adjustment: Adjustment, target: inout PagePosition) -> CapacityStatus {
        let record = ScreenRecord.containing(cursor)
        let history = ScreenPageHeader.history(for: record)
        var page = HistoryEditDescriptor(grid: history.grid, source: target.node, storage: history.storage,
                                         result: nil, maximum_page_bytes: history.maximum_page_bytes)
        let visibleRows = history.grid.pointee.rows
        let original = pin
        let ownsCursor = target.node == original.node
        if adjustment != .split { record.pointee.accessibility_revision &+= 1 }
        let outcome = withUnsafeMutablePointer(to: &page) { HistoryPageEdit(edit: $0).adjust(adjustment, at: target.y) }
        switch outcome {
        case .outOfMemory: return .outOfMemory
        case .outOfSpace: return .outOfSpace
        case .copyFailed: preconditionFailure("Cannot copy a page into its enlarged replacement")
        case .unchanged: return .success
        case .committed:
            if adjustment == .split {
                // A split keeps the source alive. Transfer cursor-owned
                // references only when its registered row moved into the tail.
                let destination = pin
                if destination.node != original.node {
                    cursor.pointee.page_pin.pointee.coordinates = original
                    change(to: destination)
                }
            } else if ownsCursor {
                // Rebinding a hyperlink can replace the page again. Read the
                // registered pin after restoring references to get its final node.
                restoreReferences()
                reload(tail: page.grid.pointer(to: \.pages.last)!, visibleRows: visibleRows)
                target.node = pin.node
            } else { target.node = page.result }
            return .success
        }
    }

    private func splitForStyle() -> CapacityStatus {
        let original = pin
        let view = HistoryPageView(borrowing: page(original))
        let upper = view.capacity(from: 0, to: original.y + 1)
        let lower = view.capacity(from: original.y, to: view.rows.pointee)
        // Include the cursor row on each side when comparing their managed storage.
        var target = original
        if PageStoreLayout(upper).regions.total < PageStoreLayout(lower).regions.total {
            if target.moveRows(1, dimensions: dimensions, forward: true) != 0 { target = original }
        }
        return adjustPage(.split, at: target)
    }

    private func internStyle(rendition: UInt32 = 0, undo: UnsafeMutableRawPointer? = nil, addOnly: Bool = false) -> Int32 {
        let header = page(pin)
        let base = header.pointee.memory.memory!
        let styles = header.pointee.styles
        let storage = PageReferenceStorage(table: (base + Int(styles.table)).assumingMemoryBound(to: UInt16.self),
                                           items: base + Int(styles.items))
        let bounds = PageReferenceBounds(capacity: UInt16(styles.layout.cap), mask: styles.layout.table_mask)
        let key = UnsafeMutableRawPointer(cursor.pointer(to: \.style)!)
        if addOnly { return addPageStyle(storage, &header.pointee.styles.ledger, bounds, key, 0) }
        return replacePageStyle(storage, &header.pointee.styles.ledger, bounds, key,
                                .init(rendition: rendition, previous: cursor.pointee.style_id, undo: undo))
    }

    private func updateStyle(rendition: UInt32 = 0, undo: UnsafeMutableRawPointer? = nil) -> CapacityStatus {
        var id = internStyle(rendition: rendition, undo: undo)
        if id < 0 {
            // The previous reference was released before asking for more space.
            cursor.pointee.style_id = 0
            var status = adjustPage(id == -2 ? .rehash : .styles, at: pin)
            if status == .outOfSpace { status = splitForStyle() }
            guard status == .success else { return status }
            id = internStyle(addOnly: true)
            if id == -1 { return .outOfMemory }
            if id == -2 { return .success }
        }
        cursor.pointee.style_id = UInt16(id)
        return .success
    }

    func setStyle(_ rendition: UInt32?) -> CapacityStatus {
        guard let rendition else { return updateStyle() }
        // The rendition decoder copies the old value only for an actual change.
        let bytes = PageStyleKeys().valueBytes
        return withUnsafeTemporaryAllocation(byteCount: bytes, alignment: MemoryLayout<UInt32>.alignment) { previous in
            let status = updateStyle(rendition: rendition, undo: previous.baseAddress!)
            if status != .success {
                UnsafeMutableRawPointer(cursor.pointer(to: \.style)!).copyMemory(from: previous.baseAddress!, byteCount: bytes)
                if updateStyle() != .success { resetStyle() }
            }
            return status
        }
    }

    private func resetStyle() {
        cursor.pointee.style = .init(repeating: 0)
        cursor.pointee.style_id = 0
    }

    func bindStyle(_ reason: StyleBinding) {
        if reason == .replaced {
            // A replacement mapping has no reference for the cursor's old ID.
            let id = internStyle(addOnly: true)
            if id < 0 { resetStyle() } else { cursor.pointee.style_id = UInt16(id) }
        } else if updateStyle() != .success {
            resetStyle()
        }
    }
}
