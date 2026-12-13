// Page dimensions live in the resident node header, even when the cell
// mapping has been discarded. Walk one page at a time for both axes.
nonisolated extension PagePosition {
    // Only link and dimension metadata are touched. Reading the cells of a
    // yielded chunk is a separate operation which may restore compressed data.
    mutating func takeChunk(through bound: Self?, remaining: UnsafeMutablePointer<UInt>?, dimensions: Int,
                            forward: Bool, into output: inout ScreenPageChunk) -> UInt8 {
        let page = node!
        let height = UInt16(PageDimensions(page, offset: dimensions).rows)
        var start = forward ? y : 0
        var end = forward ? height : y + 1
        let atBound = bound?.node == page
        if let bound, atBound {
            if forward { end = bound.y + 1 } else { start = bound.y }
        }
        guard start < end else { return 0 }
        if let remaining {
            let count = UInt16(min(remaining.pointee, UInt(end - start)))
            guard count != 0 else { return 0 }
            if forward { end = start + count } else { start = end - count }
            remaining.pointee -= UInt(count)
        }
        output = ScreenPageChunk(node: page, start: start, end: end)
        guard !atBound, remaining?.pointee != 0,
              let adjacent = forward ? page.pointee.next : page.pointee.prev else { return 1 }
        let shape = PageDimensions(adjacent, offset: dimensions)
        // Count limits advance the original coordinate, clipping its column
        // to the next page. Unbounded and row-bounded cursors begin at column zero.
        let column = remaining == nil ? 0 : min(x, UInt16(shape.columns - 1))
        self = Self(node: adjacent, y: forward ? 0 : UInt16(shape.rows - 1), x: column, garbage: false)
        return 2
    }

    func precedes(_ other: Self) -> Bool {
        if node == other.node { return y == other.y ? x < other.x : y < other.y }
        var next = node!.pointee.next
        while let page = next {
            if page == other.node { return true }
            next = page.pointee.next
        }
        return false
    }

    // Measure from the leading or trailing edge of the entire chain.
    // Distance zero from the trailing edge denotes the end boundary.
    static func locate(edge: PageChain.Page, distance: UInt, fromEnd: Bool, dimensions: Int) -> Self? {
        var current: PageChain.Page? = edge
        var remaining = distance
        while let page = current {
            let count = PageDimensions(page, offset: dimensions).rows
            if fromEnd ? remaining <= count : remaining < count {
                return Self(node: page, y: UInt16(fromEnd ? count - remaining : remaining), x: 0, garbage: false)
            }
            remaining -= count
            current = fromEnd ? page.pointee.prev : page.pointee.next
        }
        return nil
    }

    func absoluteRow(last: PageChain.Page, total: Int, dimensions: Int) -> Int {
        var start = total
        var page = last
        while true {
            start -= Int(PageDimensions(page, offset: dimensions).rows)
            if page == node { return start + Int(y) }
            page = page.pointee.prev!
        }
    }

    // Relative coordinates use a 32-bit screen row, even on 64-bit hosts.
    func rowDistance(to target: Self, dimensions: Int) -> Int {
        var page = node!
        if page == target.node { return Int(target.y) - Int(y) }
        var distance = Int(PageDimensions(page, offset: dimensions).rows) - Int(y)
        while let next = page.pointee.next {
            page = next
            if page == target.node {
                let result = distance + Int(target.y)
                return result <= UInt32.max ? result : -1
            }
            distance += Int(PageDimensions(page, offset: dimensions).rows)
            if distance > UInt32.max { return -1 }
        }
        return -1
    }

    mutating func moveRows(_ distance: UInt, dimensions: Int, forward: Bool) -> UInt {
        var page = node!
        var size = PageDimensions(page, offset: dimensions)
        let row = UInt(y)
        let available = forward ? size.rows - 1 - row : row
        garbage = false
        if distance <= available {
            y = UInt16(forward ? row + distance : row - distance)
            return 0
        }

        var remaining = distance - available
        while let next = forward ? page.pointee.next : page.pointee.prev {
            page = next
            size = PageDimensions(page, offset: dimensions)
            if remaining <= size.rows {
                node = page
                y = UInt16(forward ? remaining - 1 : size.rows - remaining)
                // Only the destination width clips the original column.
                x = min(x, UInt16(size.columns - 1))
                return 0
            }
            remaining -= size.rows
        }
        node = page
        y = forward ? UInt16(size.rows - 1) : 0
        x = min(x, UInt16(size.columns - 1))
        return remaining
    }

    mutating func wrap(_ distance: UInt, dimensions: Int, forward: Bool) -> Bool {
        var page = node!
        var remaining = distance
        var size = PageDimensions(page, offset: dimensions)
        let sameRow = forward ? size.columns - 1 - UInt(x) : UInt(x)
        if remaining <= sameRow {
            x = UInt16(forward ? UInt(x) + remaining : UInt(x) - remaining)
            return true
        }
        var index = UInt(y) * size.columns + UInt(x)
        let firstRow = y
        while true {
            let count = size.rows * size.columns
            let available = forward ? count - 1 - index : index
            if remaining <= available {
                let target = forward ? index + remaining : index - remaining
                node = page
                y = UInt16(target / size.columns)
                x = UInt16(target % size.columns)
                if y != firstRow { garbage = false }
                return true
            }
            remaining -= available + 1
            repeat {
                guard let next = forward ? page.pointee.next : page.pointee.prev else { return false }
                page = next
                size = PageDimensions(page, offset: dimensions)
            } while size.rows == 0
            garbage = false
            index = forward ? 0 : size.rows * size.columns - 1
        }
    }
}

nonisolated struct PageDimensions {
    let columns: UInt
    let rows: UInt

    init(_ page: PageChain.Page, offset: Int) {
        let address = UnsafeRawPointer(page) + offset
        columns = UInt(address.load(as: UInt16.self))
        rows = UInt(address.load(fromByteOffset: MemoryLayout<UInt16>.stride, as: UInt16.self))
    }
}
