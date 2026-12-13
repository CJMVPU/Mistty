// Fixed-width rows keep their absolute positions even when a wider grid splits
// their page. Publish new links and pin coordinates together after all copies.
nonisolated struct RectangularResizeStorage {
    let growth: UnsafeMutablePointer<HistoryTail>
    let storage: UnsafePointer<HistoryNodeStorage>
    let allocator: HistoryBlockAllocator
    let columns: UnsafeMutablePointer<UInt16>
    let active_height: UnsafeMutablePointer<UInt16>
    let checkpoint: UnsafeMutablePointer<HeightCheckpoint>?

    private var pages: HistoryPageChain { HistoryPageChain(context: storage.pointee) }

    private var chain: PageChain.Chain { growth.pointee.edges.chain }
    private var pins: UnsafePointer<TrackedPinStorage> { growth.pointee.edges.pins }
    private var bytes: UnsafeMutablePointer<Int> { growth.pointee.edges.bytes }
    private var serial: UnsafeMutablePointer<UInt64> { growth.pointee.serial }

    func resize(width: UInt16, height: UInt16, pullHistory: Bool) -> Bool {
        let originalSerial = serial.pointee
        var reserved = ScreenPageChain()
        defer { retire(reserved.first, total: nil) }
        let oldHeight = active_height.pointee
        let added = height > oldHeight ? height - oldHeight : 0
        let available = pullHistory ? growth.pointee.edges.total.pointee - Int(oldHeight) : 0
        let needed = UInt16(max(0, Int(added) - available))
        guard resizeColumns(to: width, reserving: needed, into: &reserved) else {
            serial.pointee = originalSerial
            return false
        }
        if height < oldHeight {
            guard let trimmed = trimBlankRows(limit: oldHeight - height) else {
                serial.pointee = originalSerial
                return false
            }
            growth.pointee.edges.total.pointee -= Int(trimmed)
        }
        active_height.pointee = height
        if needed > 0 {
            growth.pointee.edges.activeRows = height
            let grown = pages.grow(&growth.pointee, count: Int(needed), width: width, reserved: &reserved)
            precondition(grown, "Height growth must fit the reserved pages")
        }
        if added > 0, pullHistory, growth.pointee.viewportMode == .pin {
            let top = PagePosition.locate(edge: chain.pointee.last!, distance: UInt(height), fromEnd: true, dimensions: growth.pointee.dimensions)!
            if top.rowDistance(to: growth.pointee.viewport.pointee, dimensions: growth.pointee.dimensions) >= 0 {
                growth.pointee.viewportMode = .active
            }
        }
        return true
    }

    private func resizeColumns(to width: UInt16, reserving needed: UInt16, into reserved: inout ScreenPageChain) -> Bool {
        let old = columns.pointee
        if width == old { return reserve(after: chain.pointee.last!, width: width, rows: needed, into: &reserved) }
        if width < old || canWidenInPlace(to: width) {
            guard reserve(after: chain.pointee.last!, width: width, rows: needed, into: &reserved) else { return false }
            var node = chain.pointee.first
            while let page = node {
                let header = pages.resident(page)
                if width < old { truncate(HistoryPageView(borrowing: header), to: width, from: old) }
                header.pointee.size.cols = width
                node = page.pointee.next
            }
            if width < old {
                for index in 0..<pins.pointee.count {
                    let slot = pins.pointee.items![index]!
                    slot.pointee.x = min(slot.pointee.x, width - 1)
                }
            }
        } else {
            var staged = ScreenPageChain()
            var source = chain.pointee.first
            while let page = source {
                guard stage(page, into: &staged, width: width) else {
                    retire(staged.first, total: bytes)
                    return false
                }
                source = page.pointee.next
            }
            guard reserve(after: staged.last!, width: width, rows: needed, into: &reserved) else {
                retire(staged.first, total: bytes)
                return false
            }
            let previous = chain.pointee.first
            transferPins(from: previous, to: staged.first)
            chain.pointee = staged
            retire(previous, total: bytes)
        }
        columns.pointee = width
        return true
    }

    // Newly exposed columns read back as default cells. Plain rows can drop
    // their suffix directly; only managed cells have page-owned references.
    private func truncate(_ page: HistoryPageView, to width: UInt16, from old: UInt16) {
        let span = Int(width)..<Int(old)
        let erase = ScreenRowErase(range: page.range, memory: page.memory)
        for index in 0..<Int(page.rows.pointee) {
            let row = page.headers + index
            let offset = Int(UInt32(truncatingIfNeeded: row.pointee))
            let cells = (page.memory + offset).assumingMemoryBound(to: UInt64.self)
            let suffix = cells + span.lowerBound
            if row.pointee & EraseRowFlag.managed == 0 {
                suffix.update(repeating: 0, count: span.count)
            } else if UnsafeBufferPointer(start: suffix, count: span.count).contains(where: { $0 != 0 }) {
                erase.erase(row, cells, span)
            } else {
                row.pointee = erase.remainingFlags(row.pointee, cells: cells)
            }
        }
    }

    private func reserve(after last: PageChain.Page, width: UInt16, rows: UInt16, into reserved: inout ScreenPageChain) -> Bool {
        let tail = pages.header(last).pointee
        var remaining = Int(rows) - Int(tail.capacity.rows - tail.size.rows)
        guard remaining > 0 else { return true }
        let layout = HistoryPageChain.standardLayout(width: width)
        while remaining > 0 {
            guard let page = pages.acquire(layout, exact: false, serial: &serial.pointee, total: nil) else { return false }
            PageChain.insert(&reserved, after: reserved.last, page: page)
            remaining -= Int(layout.capacity.rows)
        }
        return true
    }

    private func canWidenInPlace(to width: UInt16) -> Bool {
        var source = chain.pointee.first
        while let node = source {
            let header = pages.header(node)
            guard header.pointee.capacity.cols >= width, pages.cold(node).pointee.encoded == nil else { return false }
            let page = HistoryPageView(borrowing: header)
            let last = Int(header.pointee.size.cols - 1)
            for y in 0..<Int(header.pointee.size.rows) {
                let offset = Int(UInt32(truncatingIfNeeded: page.headers[y]))
                let cell = (page.memory + offset).assumingMemoryBound(to: UInt64.self)[last]
                if cell & CellWord.wide == CellWord.wide { return false }
            }
            source = node.pointee.next
        }
        return true
    }

    // Snapshot a cold mapping for the duration of the read. Restoring the live
    // mapping here would change the source even when the transaction rolls back.
    private func withPreservedView<T>(_ node: PageChain.Page, _ body: (HistoryPageView) -> T) -> T? {
        HistoryPageResidency.withPreservedPage(pages.header(node), block: pages.cold(node).pointee,
                                              allocator: allocator) {
            body(HistoryPageView(borrowing: $0))
        }
    }

    private func stage(_ page: PageChain.Page, into staged: inout ScreenPageChain, width: UInt16) -> Bool {
        let original = pages.header(page).pointee.capacity
        return withPreservedView(page) { source in
            let count = source.rows.pointee
            var copied = staged.last.map { append(from: source, to: $0, startingAt: 0) } ?? 0
            var capacity = original
            if !PageStoreLayout.adjust(&capacity, columns: width) {
                capacity.cols = width
                capacity.rows = min(count, original.rows)
            }
            while copied < count {
                guard var next = create(capacity) else { return false }
                var written = append(from: source, to: next, startingAt: copied)
                if written == 0 {
                    // A row's metadata can exceed the adjusted capacity. Give it
                    // a dedicated page with the source's original side tables.
                    pages.release(next, mode: .reclaim, total: bytes)
                    var single = original
                    single.cols = width
                    single.rows = 1
                    guard let dedicated = create(single) else { return false }
                    next = dedicated
                    written = append(from: source, to: next, startingAt: copied)
                    guard written > 0 else {
                        pages.release(next, mode: .reclaim, total: bytes)
                        return false
                    }
                }
                PageChain.insert(&staged, after: staged.last, page: next)
                copied += written
            }
            return true
        } ?? false
    }

    private func create(_ capacity: HistoryCapacity) -> PageChain.Page? {
        pages.acquire(ScreenPageHeader.layout(capacity), exact: false, serial: &serial.pointee, total: bytes)
    }

    private func append(from source: HistoryPageView, to node: PageChain.Page, startingAt start: UInt16) -> UInt16 {
        let destination = pages.view(node)
        let capacity = pages.header(node).pointee.capacity.rows
        let count = min(capacity - destination.rows.pointee, source.rows.pointee - start)
        let copy = destination.rowCopier(from: source)
        for index in 0..<count {
            let y = destination.rows.pointee
            destination.rows.pointee += 1
            do {
                try copy.copy(sourceRow: source.headers + Int(start + index), to: destination.headers + Int(y))
            } catch {
                destination.retire(from: y, end: y + 1)
                return index
            }
        }
        return count
    }

    private func trimBlankRows(limit: UInt16) -> UInt16? {
        var total: UInt16 = 0
        while total < limit, let node = chain.pointee.last {
            let height = pages.header(node).pointee.size.rows
            var floor = height - min(height, limit - total)
            for index in 0..<pins.pointee.count {
                let pin = pins.pointee.items![index]!.pointee
                if pin.node == UnsafeMutableRawPointer(node) { floor = max(floor, pin.y + 1) }
            }
            func end(of borrowed: HistoryPageView) -> UInt16 {
                var y = height
                while y > floor {
                    let offset = UInt32(truncatingIfNeeded: borrowed.headers[Int(y - 1)])
                    let cells = (borrowed.memory + Int(offset)).assumingMemoryBound(to: UInt64.self)
                    if CellWord.hasText(cells, in: 0..<Int(borrowed.columns.pointee)) { break }
                    y -= 1
                }
                return y
            }
            let y: UInt16
            if checkpoint != nil {
                guard let bound = withPreservedView(node, end) else { return nil }
                y = bound
            } else { y = end(of: pages.view(node)) }
            guard y < height else { return total }
            total += height - y
            if let checkpoint {
                if y == 0 {
                    PageChain.remove(chain, page: node)
                    bytes.pointee -= pages.retainedBytes(node)
                    PageChain.insert(&checkpoint.pointee.suffix, after: nil, page: node)
                } else {
                    checkpoint.pointee.partial = node
                    checkpoint.pointee.partial_serial = node.pointee.serial
                    checkpoint.pointee.partial_rows = height
                    invalidate(node)
                    pages.header(node).pointee.size.rows = y
                }
            } else {
                if height > 1 { invalidate(node) }
                pages.view(node).retire(from: y, end: height)
                if y == 0 {
                    PageChain.remove(chain, page: node)
                    pages.release(node, mode: .reclaim, total: bytes)
                }
            }
            if y > 0 { return total }
        }
        return total
    }

    private func invalidate(_ node: PageChain.Page) {
        node.pointee.serial = serial.pointee
        serial.pointee += 1
    }

    private func retire(_ first: PageChain.Page?, total: UnsafeMutablePointer<Int>?) {
        var page = first
        while let current = page {
            page = current.pointee.next
            pages.release(current, mode: .reclaim, total: total)
        }
    }

    // Walk source and destination in tandem. A pin's absolute row is relative
    // to the start of its source page, even if that page spans multiple targets.
    private func transferPins(from first: PageChain.Page?, to target: PageChain.Page?) {
        var source = first
        var destination = target
        var offset = 0
        while let page = source {
            for index in 0..<pins.pointee.count {
                let pin = pins.pointee.items![index]!
                guard pin.pointee.node == UnsafeMutableRawPointer(page) else { continue }
                var node = destination!
                var y = offset + Int(pin.pointee.y)
                var height = Int(pages.header(node).pointee.size.rows)
                while y >= height {
                    y -= height
                    node = node.pointee.next!
                    height = Int(pages.header(node).pointee.size.rows)
                }
                pin.pointee.node = UnsafeMutableRawPointer(node)
                pin.pointee.y = UInt16(y)
            }
            offset += Int(pages.header(page).pointee.size.rows)
            while let node = destination {
                let height = Int(pages.header(node).pointee.size.rows)
                if offset < height { break }
                offset -= height
                destination = node.pointee.next
            }
            source = page.pointee.next
        }
    }
}
