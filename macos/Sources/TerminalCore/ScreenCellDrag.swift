// Select a cell when the drag crosses the point 60% of the way through it.
// Linear selections wrap at line ends; rectangles stay within each edge row.
nonisolated extension DragPixels {
    func select(start: inout PagePosition, end: inout PagePosition, dimensions: Int) -> Bool {
        guard columns > 0, cellWidth > 0 else { return false }
        let lastPixel = UInt32(clamping: UInt64(columns) * UInt64(cellWidth)) - 1
        let clickFraction = fraction(clickX, lastPixel: lastPixel)
        let dragFraction = fraction(dragX, lastPixel: lastPixel)
        let click = start
        let drag = end
        let reversed: Bool
        if sameCellOrColumn(click, drag) {
            reversed = dragFraction < clickFraction
        } else {
            reversed = rectangle ? drag.x < click.x : drag.precedes(click)
        }

        let threshold = UInt32((Double(cellWidth) * 0.6).rounded())
        let includeClick = reversed ? clickFraction >= threshold : clickFraction < threshold
        let includeDrag = reversed ? dragFraction < threshold : dragFraction >= threshold
        if !includeClick { start = adjacent(click, forward: !reversed, dimensions: dimensions) }
        if !includeDrag { end = adjacent(drag, forward: reversed, dimensions: dimensions) }
        if !includeClick && (sameCellOrColumn(click, drag) || sameCellOrColumn(end, click)) { return false }
        return includeDrag || !sameCellOrColumn(start, drag)
    }

    private func fraction(_ value: Double, lastPixel: UInt32) -> UInt32 {
        let pixel: UInt32 = value > 0 ? UInt32(min(value, Double(UInt32.max))) : 0
        return min(lastPixel, pixel - min(paddingLeft, pixel)) % cellWidth
    }

    private func sameCellOrColumn(_ lhs: PagePosition, _ rhs: PagePosition) -> Bool {
        lhs.x == rhs.x && (rectangle || (lhs.y == rhs.y && lhs.node == rhs.node))
    }

    private func adjacent(_ pin: PagePosition, forward: Bool, dimensions: Int) -> PagePosition {
        var result = pin
        if rectangle {
            let last = UInt16(PageDimensions(pin.node!, offset: dimensions).columns - 1)
            if forward {
                result.x = pin.x < last ? pin.x + 1 : last
            } else if pin.x > 0 {
                result.x -= 1
            }
        } else if !result.wrap(1, dimensions: dimensions, forward: forward) {
            return pin
        }
        return result
    }
}
