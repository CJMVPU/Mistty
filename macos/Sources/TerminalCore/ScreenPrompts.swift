// Shell integration marks rows as primary or continuation prompts. Only
// the current page's packed row headers are borrowed while scanning.
nonisolated struct ScreenPrompts {
    let reader: UnsafePointer<ScreenPageReader>
    private var dimensions: Int { reader.pointee.dimensions }
    private var page: PageChain.Page?
    private var rows: UnsafePointer<UInt64>?

    init(reader: UnsafePointer<ScreenPageReader>) { self.reader = reader }

    private enum Marker: UInt64 { case none, primary, continuation }

    private mutating func marker(_ pin: PagePosition) -> Marker {
        if page != pin.node {
            page = pin.node
            rows = reader.pointee.page(pin.node!).pointee.rowHeaders
        }
        return Marker(rawValue: (rows![Int(pin.y)] >> 37) & 3)!
    }

    private func adjacent(_ pin: PagePosition, forward: Bool) -> PagePosition? {
        var next = pin
        return next.moveRows(1, dimensions: dimensions, forward: forward) == 0 ? next : nil
    }

    private func atLimit(_ pin: PagePosition, _ limit: PagePosition?) -> Bool {
        guard let limit else { return false }
        return limit.node == pin.node && limit.y == pin.y && limit.x == pin.x
    }

    // Most history rows have no marker. Walk their packed headers in place,
    // resolving a page link only at an edge.
    private mutating func firstMarked(from start: PagePosition?, forward: Bool, limit: PagePosition?) -> PagePosition? {
        var current = start
        while var pin = current {
            if marker(pin) != .none { return pin }
            let height = Int(PageDimensions(pin.node!, offset: dimensions).rows)
            var end = forward ? height - 1 : 0
            if let limit, limit.node == pin.node && limit.x == pin.x,
               forward ? limit.y >= pin.y : limit.y <= pin.y { end = Int(limit.y) }
            let headers = rows!
            var index = Int(pin.y)
            while index != end {
                index += forward ? 1 : -1
                if headers[index] & (3 << 37) != 0 {
                    pin.y = UInt16(index)
                    pin.garbage = false
                    return pin
                }
            }
            pin.y = UInt16(end)
            current = atLimit(pin, limit) ? nil : adjacent(pin, forward: forward)
        }
        return nil
    }

    mutating func next(from cursor: inout PagePosition?, forward: Bool, limit: PagePosition? = nil) -> PagePosition? {
        guard var pin = firstMarked(from: cursor, forward: forward, limit: limit) else {
            cursor = nil
            return nil
        }
        let kind = marker(pin)
        let following = atLimit(pin, limit) ? nil : adjacent(pin, forward: forward)
        cursor = following
        if forward {
            while let next = cursor, marker(next) == .continuation {
                cursor = atLimit(next, limit) ? nil : adjacent(next, forward: true)
            }
        } else if kind == .continuation {
            var earliest = pin
            cursor = nil
            var previous = following
            while let prior = previous, !atLimit(prior, limit) {
                let preceding = marker(prior)
                if preceding == .none {
                    pin = earliest
                    cursor = prior
                    break
                }
                previous = adjacent(prior, forward: false)
                if preceding == .primary {
                    pin = prior
                    cursor = previous
                    break
                }
                earliest = prior
            }
        }
        pin.x = 0
        return pin
    }

    mutating func jump(from current: PagePosition, count: UInt, forward: Bool) -> PagePosition? {
        guard count > 0, var start = adjacent(current, forward: forward) else { return nil }
        if forward && marker(current) != .none {
            while marker(start) == .continuation, let next = adjacent(start, forward: true) { start = next }
        }
        var cursor: PagePosition? = start
        var result: PagePosition?
        var remaining = count
        while remaining > 0, let found = next(from: &cursor, forward: forward) {
            result = found
            remaining -= 1
        }
        return result
    }
}
