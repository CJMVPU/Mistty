nonisolated extension ReflowRow {
    enum StoreError: Error { case discard, outOfMemory }
    private enum Growth { case enlarged, split }

    mutating func appendPage() -> Bool {
        let grid = source.pointee.grid.pointee
        let previous = writer.pointee.node
        let deferred = writer.pointee.deferred
        let width = writer.pointee.width
        var capacity = source.pointee.capacity
        if !PageStoreLayout.adjust(&capacity, columns: width) {
            capacity.cols = width
            capacity.rows = min(source.pointee.height, HistoryCapacity.standard.rows)
        }
        let growth = grid.history.growth
        guard let next = grid.pages.acquire(ScreenPageHeader.layout(capacity), exact: false, serial: &growth.serial.pointee,
                                            total: growth.edges.bytes) else { return false }
        grid.pages.header(next).pointee.size.rows = 1
        PageChain.insert(grid.chain, after: previous, page: next)
        source.pointee.bind(node: next, writer: &writer.pointee)
        writer.pointee.deferred = deferred
        return true
    }

    @discardableResult
    private mutating func grow(_ dimension: HistoryPageEdit.Dimension) throws(StoreError) -> Growth {
        let x = writer.pointee.x
        let y = writer.pointee.y
        let (outcome, replacement) = source.pointee.grid.pointee.history.adjust(writer.pointee.node, dimension: dimension)
        switch outcome {
        case .committed:
            source.pointee.bind(node: replacement!, writer: &writer.pointee)
            writer.pointee.position(x: x, y: y)
            return .enlarged
        case .outOfSpace:
            guard y > 0 else {
                source.pointee.grid.pointee.report_reflow(3)
                throw .discard
            }
            try splitLastRow(x: x, y: y)
            // The copied cell owns any suffix or link already written.
            // Continue only the resource operation that requested growth.
            return .split
        case .outOfMemory: throw .outOfMemory
        default: preconditionFailure("Cannot copy a page into its enlarged replacement")
        }
    }

    private mutating func splitLastRow(x: UInt16, y: UInt16) throws(StoreError) {
        let previous = source.pointee.destination
        let oldNode = writer.pointee.node
        assert(y == previous.rows.pointee - 1 && !writer.pointee.pending)
        guard appendPage() else { throw .outOfMemory }
        let next = source.pointee.destination
        writer.pointee.position(x: x, y: 0)
        do {
            try next.rowCopier(from: previous).copy(sourceRow: previous.headers + Int(y), to: next.headers)
        } catch { throw .outOfMemory }
        // Include pins placed on the destination by earlier source rows.
        for slot in source.pointee.pins {
            let pin = slot!
            guard pin.pointee.node == UnsafeMutableRawPointer(oldNode), pin.pointee.y == y else { continue }
            pin.pointee.node = UnsafeMutableRawPointer(writer.pointee.node)
            pin.pointee.y = 0
        }
        previous.retire(from: y, end: y + 1)
    }

    mutating func transfer(_ position: UnsafePointer<UInt64>, word: UInt64) throws(StoreError) {
        if word & CellWord.contentTag == 1 { try copyGrapheme(position) }
        if word & CellWord.hyperlink != 0 { try copyLink(position) }
        let id = CellWord.style(word)
        if id != 0 { try copyStyle(id) }
    }

    private mutating func copyGrapheme(_ position: UnsafePointer<UInt64>) throws(StoreError) {
        let input = source.pointee.input
        let stored = PageGraphemes(base: input.memory, layout: input.range.graphemes)
        let key = UInt32(UnsafeRawPointer(position) - UnsafeRawPointer(input.memory!))
        let suffix = stored.lookup(key)!
        let scalars = (input.memory + Int(suffix.offset)).assumingMemoryBound(to: UInt32.self)
        while true {
            let destination = source.pointee.destination
            let graphemes = PageGraphemes(base: destination.memory, layout: destination.range.graphemes)
            if graphemes.map.size.pointee >= graphemes.map.capacity {
                try grow(.graphemes)
                continue
            }
            let offset = UInt32(UnsafeMutableRawPointer(writer.pointee.cell) - destination.memory)
            source.pointee.grid.pointee.metrics?.pointee.grapheme_set_attempts += 1
            switch graphemes.set(offset, row: writer.pointee.row, codepoints: .init(start: scalars, count: suffix.count), arena: destination.range.arena) {
            case .success: return
            case .arenaFull:
                source.pointee.grid.pointee.metrics?.pointee.grapheme_allocation_retries += 1
                try grow(.graphemes)
            case .mapFull:
                source.pointee.grid.pointee.report_reflow(0)
                let mask: UInt64 = 3 | 0xffffff << CellWord.contentShift
                writer.pointee.cell.pointee = (writer.pointee.cell.pointee & ~mask) | (0xfffd << CellWord.contentShift)
                return
            }
        }
    }

    private mutating func copyLink(_ position: UnsafePointer<UInt64>) throws(StoreError) {
        let input = source.pointee.input
        let sourceLinks = PageCellMap<UInt16>(base: input.memory, layout: input.range.hyperlinks.map)
        let id = sourceLinks.lookup(UInt32(UnsafeRawPointer(position) - UnsafeRawPointer(input.memory!)))!
        let slot = Int(id & 7)
        while true {
            let destination = source.pointee.destination
            let links = PageHyperlinks(base: destination.memory, store: destination.range.hyperlinks)
            if links.map.size.pointee >= links.map.capacity * 80 / 100 {
                try grow(.links)
                continue
            }
            let cached = source.pointee.linkIDs[slot]
            let chosen: UInt16
            if UInt16(cached >> 16) == id {
                chosen = UInt16(truncatingIfNeeded: cached)
                links.retain(chosen)
            } else {
                let interner = PageHyperlinkInterner(base: destination.memory, store: destination.links)
                source.pointee.grid.pointee.metrics?.pointee.hyperlink_intern_attempts += 1
                let result = interner.retain(sourceBase: input.memory, sourceItems: input.links.values.items, id: id)
                if result < 0 {
                    try grow(result == -1 ? .strings : (result == -2 ? .links : .rehash))
                    continue
                }
                chosen = UInt16(result)
                source.pointee.linkIDs[slot] = UInt32(id) << 16 | UInt32(chosen)
            }
            let offset = UInt32(UnsafeMutableRawPointer(writer.pointee.cell) - destination.memory)
            if !links.set(offset, row: writer.pointee.row, id: chosen) {
                source.pointee.grid.pointee.report_reflow(1)
                source.pointee.linkIDs[slot] = 0
                links.release(chosen)
                writer.pointee.cell.pointee &= ~CellWord.hyperlink
            }
            return
        }
    }

    private mutating func copyStyle(_ id: UInt16) throws(StoreError) {
        var retried = false
        while true {
            let result = source.pointee.styles.acquire(id, count: 1, cache: &source.pointee.styleIDs)
            if result > 0 {
                writer.pointee.cell.pointee |= UInt64(result) << CellWord.styleShift
                writer.pointee.row.pointee |= EraseRowFlag.styled
                return
            }
            if retried {
                source.pointee.grid.pointee.report_reflow(2)
                return
            }
            retried = try grow(result == -1 ? .styles : .rehash) == .enlarged
        }
    }
}

nonisolated extension PageStyleTransfer {
    func acquire(_ id: UInt16, count: UInt16, cache: inout SIMD8<UInt32>) -> Int32 {
        let slot = Int(id & 7)
        let record = cache[slot]
        let known = record >> 16 == UInt32(id) ? UInt16(truncatingIfNeeded: record) : 0
        let result = acquire(id, known: known, count: count)
        if result > 0, known == 0 { cache[slot] = UInt32(id) << 16 | UInt32(result) }
        return result
    }

    func copyRun(
        _ source: UnsafePointer<UInt64>, _ destination: UnsafeMutablePointer<UInt64>, _ count: UInt16, _ row: UnsafeMutablePointer<UInt64>,
        _ cache: inout SIMD8<UInt32>
    ) -> UInt16 {
        var index = 0
        while index < Int(count) {
            let first = index
            let id = CellWord.style(source[index])
            index += 1
            while index < Int(count), CellWord.style(source[index]) == id { index += 1 }
            let length = index - first
            var chosen = id
            if id != 0 {
                let result = acquire(id, count: UInt16(length), cache: &cache)
                guard result > 0 else { return UInt16(first) }
                chosen = UInt16(result)
                row.pointee |= EraseRowFlag.styled
            }
            PageStyleTransfer.writeRun(source: source + first, destination: destination + first, count: length, original: id, chosen: chosen)
        }
        return count
    }
}
