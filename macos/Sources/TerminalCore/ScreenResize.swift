/// Cursor references belong to the old page until the new geometry commits.
/// The pin registry moves the cursor, selection and image placement pins with their cells.
nonisolated struct ScreenResize {
    let fields: ScreenResizeFields

    private var active: ActiveScreenCursor { .init(cursor: fields.cursor, access: fields.access) }
    private var dimensions: Int { fields.access.pointee.dimensions }
    private var top: PagePosition {
        PagePosition.locate(edge: fields.tail.pointee!, distance: UInt(fields.rows.pointee),
                            fromEnd: true, dimensions: dimensions)!
    }

    private func savedPosition() -> PagePosition? {
        guard let saved = fields.saved, saved.pointee.x < fields.cols.pointee else { return nil }
        var position = top
        guard position.moveRows(UInt(saved.pointee.y), dimensions: dimensions, forward: true) == 0,
              saved.pointee.x < PageDimensions(position.node!, offset: dimensions).columns else { return nil }
        position.x = saved.pointee.x
        return position
    }

    func run() -> Bool {
        fields.revision.pointee &+= 1
        let grid = fields.grid!
        var saved: PinSlot?
        if let position = savedPosition() {
            guard fields.allow?(true) != false,
                  let tracked = TrackedPins.create(fields.pins, grid.pointee.allocator) else { return false }
            tracked.pointee.setPosition(position)
            saved = tracked
        }
        defer { if let saved { TrackedPins.release(fields.pins, saved) } }

        let cursor = fields.cursor!
        let original = cursor.pointee.page_pin.pointee
        let serial = original.node.pointee.serial
        let styleID = cursor.pointee.style_id
        let linkID = cursor.pointee.hyperlink_id
        let link = cursor.pointee.hyperlink
        let style = cursor.pointee.style
        // The old page keeps these references until commit. A rollback can return
        // them to the cursor without allocating or looking up a style or hyperlink.
        cursor.pointee.style = (0, 0, 0, 0, 0, 0, 0)
        cursor.pointee.style_id = 0
        cursor.pointee.hyperlink_id = 0
        cursor.pointee.hyperlink = nil
        guard resizeGrid() else {
            cursor.pointee.style = style
            cursor.pointee.style_id = styleID
            cursor.pointee.hyperlink_id = linkID
            cursor.pointee.hyperlink = link
            return false
        }

        active.reload(tail: fields.tail, visibleRows: fields.rows.pointee)
        cursor.pointee.page_pin.pointee.garbage = false
        clearPrompt()
        cursor.pointee.style = style
        active.bindStyle(.restoring)
        if let saved { restore(saved) }
        if let link { active.bindDetachedLink(link, replaced: false) }
        // Reflow or page growth during style binding can recycle a node address.
        if cursor.pointee.page_pin.pointee.node == original.node, original.node.pointee.serial == serial {
            active.releaseReferences(original, style: styleID, link: linkID)
        }
        return true
    }

    private func resizeGrid() -> Bool {
        let grid = fields.grid!
        guard fields.allow?(false) != false, grid.pointee.apply() else { return false }
        fields.images_dirty.pointee = true
        if fields.no_history { grid.pointee.clearHistory() }
        return true
    }

    private func restore(_ pin: PinSlot) {
        let saved = fields.saved!
        let point = pin.pointee
        let position = PagePosition(node: point.node!.assumingMemoryBound(to: ScreenPageLinks.self),
                                    y: point.y, x: point.x, garbage: point.garbage)
        let row = top.rowDistance(to: position, dimensions: dimensions)
        guard row >= 0 else {
            saved.pointee.x = 0
            saved.pointee.y = 0
            saved.pointee.pending_wrap = false
            return
        }
        saved.pointee.x = point.x
        saved.pointee.y = UInt16(row)
        if saved.pointee.pending_wrap && point.x != fields.cols.pointee - 1 {
            saved.pointee.x += 1
            saved.pointee.pending_wrap = false
        }
    }

    enum Redraw: UInt8 { case full, disabled, last }

    private func clearPrompt() {
        let cursor = fields.cursor!.pointee
        // OSC 133 can mark input without marking its continuation rows. The cursor
        // semantic state tells us whether the shell is still editing a prompt.
        guard cursor.semantic_content != 0, let redraw = Redraw(rawValue: fields.redraw), redraw != .disabled else { return }
        var position = cursor.page_pin.pointee
        if redraw == .last {
            clearRows(at: position, count: 1)
            return
        }
        var prompts = ScreenPrompts(reader: fields.access.pointer(to: \.reader)!)
        var search: PagePosition? = position
        guard let start = prompts.next(from: &search, forward: false) else { return }
        position = start
        while let node = position.node {
            let height = UInt16(PageDimensions(node, offset: dimensions).rows)
            clearRows(at: position, count: height - position.y)
            position.node = node.pointee.next
            position.y = 0
        }
    }

    private func clearRows(at position: PagePosition, count: UInt16) {
        let page = ScalarPage(active.page(position))
        let rows = (page.base + Int(page.header.pointee.rows)).assumingMemoryBound(to: UInt64.self)
        // Preserve physical rows, soft wraps and prompt markers so the shell can redraw in place.
        let range = page.eraseRange(blank: 0, rows: count, left: 0, end: page.header.pointee.size.cols)
        let cleared = ScreenRowErase(range: range, memory: page.base).run(rows: rows + Int(position.y))
        fields.revision.pointee &+= UInt64(cleared)
    }
}
