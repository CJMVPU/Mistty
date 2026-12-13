// Arrow keys traverse shell input cells only. A hard line end also exposes
// the insertion point after the last written input cell.
nonisolated extension ScreenContentRows {
    mutating func promptClick(from cursor: UnsafePointer<ActiveCursorStorage>, to click: PagePosition) -> Int {
        let onInput = ContentRow.semantic(cursor.pointee.page_cell.pointee) == .input
        guard onInput || cursor.pointee.semantic_content == SelectionContent.input.rawValue else { return 0 }
        var position = cursor.pointee.page_pin.pointee.coordinates
        if position.node == click.node && position.y == click.y && position.x == click.x { return 0 }
        let forward = position.precedes(click)
        let step = forward ? 1 : -1
        var count = 0
        var firstRow = true
        while true {
            let data = row(position)
            if forward && !firstRow && !data.continuesPrompt { break }
            let targetRow = position.node == click.node && position.y == click.y
            var index = firstRow ? Int(position.x) + step : (forward ? 0 : data.count - 1)
            while index >= 0 && index < data.count {
                if ContentRow.semantic(data.cells[index]) == .input {
                    count += step
                    if targetRow && index == Int(click.x) { return count }
                }
                index += step
            }
            if forward && !data.wraps { return onInput ? count + 1 : count }
            if targetRow || (!forward && !data.continuesWrap) { break }
            guard position.moveRows(1, dimensions: dimensions, forward: forward) == 0 else { break }
            firstRow = false
        }
        return count
    }
}
