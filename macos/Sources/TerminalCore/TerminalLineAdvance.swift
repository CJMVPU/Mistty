// Both IND and a soft wrap can scroll the cursor onto a different page.
nonisolated extension TerminalScroll {
    private func moveToNextRow() -> Bool {
        if grid.y != region.bottom {
            if grid.y < grid.rows - 1 { active.vertical(1) }
            return true
        }
        guard grid.x >= region.left && grid.x <= region.right else { return true }
        screen.images_dirty.pointee = true
        if region.left != 0 || region.right != grid.columns - 1 {
            revision.pointee &+= 1
            return scroll(count: 1, up: true)
        }
        let appendHistory = region.top == 0 && (!screen.no_history || region.bottom == 0)
        let moved = adjustingImages(delta: -1, history: appendHistory) {
            history.run(appendHistory ? .above : .region, limit: region.bottom - region.top)
        }
        if moved { record(top: region.top, delta: -1) }
        return moved
    }

    func advance(softWrap: Bool) -> Bool {
        let pen = screen.cursor!
        let oldSemantic = pen.pointee.semantic_content
        let oldClear = pen.pointee.semantic_content_clear_eol
        let wrapped = softWrap && grid.x == grid.columns - 1
        if wrapped { pen.pointee.page_row.pointee |= 1 << 32 }
        pen.pointee.pending_wrap = 0
        let moved = moveToNextRow()

        // Reborrow the cursor row after movement, including a failed history growth.
        if pen.pointee.semantic_content != 0 {
            if pen.pointee.semantic_content_clear_eol != 0 {
                pen.pointee.semantic_content = 0
                pen.pointee.semantic_content_clear_eol = 0
            } else { TerminalPromptRow.continuation.set(pen.pointee.page_row) }
        } else {
            assert(pen.pointee.semantic_content_clear_eol == 0)
        }
        guard moved, softWrap else { return moved }
        active.horizontal(region.left)
        pen.pointee.semantic_content = oldSemantic
        pen.pointee.semantic_content_clear_eol = oldClear
        if oldSemantic == 2 { TerminalPromptRow.continuation.set(pen.pointee.page_row) }
        if wrapped { pen.pointee.page_row.pointee |= 1 << 33 }
        return true
    }
}
