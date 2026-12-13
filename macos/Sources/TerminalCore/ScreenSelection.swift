// Both endpoints belong to the same live screen. Ordering adjacent or
// same-page positions never requires visiting the beginning of scrollback.
nonisolated enum ScreenSelection {
    enum Order: UInt8 { case forward, reverse, mirroredForward, mirroredReverse }

    static func normalize(
        top: inout PagePosition, bottom: inout PagePosition, rectangle: Bool, dimensions: Int
    ) -> Order {
        let reverse = isReversed(top, bottom)
        if reverse { swap(&top, &bottom) }
        guard rectangle, top.x > bottom.x else { return reverse ? .reverse : .forward }
        let right = top.x
        top.x = min(bottom.x, UInt16(PageDimensions(top.node!, offset: dimensions).columns - 1))
        bottom.x = min(right, UInt16(PageDimensions(bottom.node!, offset: dimensions).columns - 1))
        return reverse ? .mirroredReverse : .mirroredForward
    }

    static func contains(top: PagePosition, bottom: PagePosition, position: PagePosition, rectangle: Bool) -> Bool {
        if rectangle && (position.x < top.x || position.x > bottom.x) { return false }
        let onFirstPage = position.node == top.node
        let onLastPage = position.node == bottom.node
        if onFirstPage {
            if position.y < top.y || (position.y == top.y && position.x < top.x) { return false }
        }
        if onLastPage {
            if position.y > bottom.y || (position.y == bottom.y && position.x > bottom.x) { return false }
        }
        if onFirstPage || onLastPage { return true }
        if top.node == bottom.node { return false }
        var page = top.node!.pointee.next
        while let current = page, current != bottom.node {
            if current == position.node { return true }
            page = current.pointee.next
        }
        return false
    }

    // The renderer supplies consecutive absolute row numbers. Keep each
    // edge's original pin (including its flags) for a linear selection.
    static func project(
        top: inout PagePosition, bottom: inout PagePosition, position: PagePosition,
        rows: SelectionRows, rectangle: Bool
    ) -> Bool {
        guard rows.row >= rows.first, rows.row <= rows.last else { return false }
        let right = rows.width - 1
        if rectangle || rows.first != rows.row {
            top = position
            top.x = rectangle ? min(rows.left, right) : 0
        }
        if rectangle || rows.last != rows.row {
            bottom = position
            bottom.x = rectangle ? min(rows.right, right) : right
        }
        return true
    }

    static func isReversed(_ start: PagePosition, _ end: PagePosition) -> Bool {
        let rows = compareRows(start, end)
        return rows > 0 || (rows == 0 && start.x > end.x)
    }

    static func compareRows(_ lhs: PagePosition, _ rhs: PagePosition) -> Int {
        if lhs.node == rhs.node { return Int(lhs.y) - Int(rhs.y) }
        var next = lhs.node!.pointee.next
        var previous = lhs.node!.pointee.prev
        while next != nil || previous != nil {
            if next == rhs.node { return -1 }
            if previous == rhs.node { return 1 }
            next = next?.pointee.next
            previous = previous?.pointee.prev
        }
        preconditionFailure("Selection endpoints must belong to the same screen")
    }
}
