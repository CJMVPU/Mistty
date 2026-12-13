// The screen remains live across every write. A wrap, insertion or capacity
// change may move the tracked cursor to another page, so only coordinates
// survive those operations.
nonisolated struct TerminalScalarWriter {
    let screen: UnsafeMutablePointer<ScalarPrintScreen>
    let operations: UnsafePointer<ScalarPrintOperations>
    var cursor: UnsafeMutablePointer<ActiveCursorStorage> { screen.pointee.cursor }
    var context: UnsafeMutableRawPointer { screen.pointee.context }
    var active: ActiveScreenCursor { .init(cursor: cursor, access: operations.pointee.access) }
    var pen: UInt64 {
        UInt64(cursor.pointee.style_id) << CellWord.styleShift | UInt64(cursor.pointee.protected_cell) << 44 |
        UInt64(cursor.pointee.semantic_content) << 46
    }
    // The active cursor always owns a resident mapping. Only the previous
    // row lookup can cross into compressed history.
    var page: ScalarPage {
        let node = UnsafeMutableRawPointer(cursor.pointee.page_pin.pointee.node!)
        return ScalarPage((node + operations.pointee.access.pointee.reader.header).assumingMemoryBound(to: PhysicalPageHeader.self))
    }
    var direct: Bool { cursor.pointee.hyperlink_id == 0 && !ScreenCharset.needsMapping(screen.pointee.charset.pointee) }
    var needsScalarRun: Bool { cursor.pointee.hyperlink_id != 0 || ScreenCharset.singleShiftPending(screen.pointee.charset.pointee) }
    var bounds: ScalarPrint.Bounds {
        .init(column: cursor.pointee.x, columns: screen.pointee.columns, left: screen.pointee.left, right: screen.pointee.right)
    }

    // A single input travels in a register; slices borrow the decoder buffer.
    func run(_ source: UnsafePointer<UInt32>?, countOrScalar: Int, flags: UInt8) -> Int {
        guard let source else {
            screen.pointee.terminal_revision.pointee &+= 1
            return self.print(UInt32(countOrScalar)) ? 1 : 0
        }
        let count = countOrScalar
        let oneRun = flags & 1 != 0
        if !oneRun && (screen.pointee.insert || !screen.pointee.wrap || self.needsScalarRun) {
            for index in 0..<count {
                screen.pointee.terminal_revision.pointee &+= 1
                if !self.print(source[index]) { return index }
            }
            return count
        }

        let cluster = oneRun ? flags & 2 != 0 : screen.pointee.cluster
        let unicode = oneRun ? flags & 4 != 0 : (!cluster || screen.pointee.left == 0)
        var batch = ScreenPrintSlice(self, cluster: cluster, unicode: unicode)
        return batch.run(source, count: count, fastOnly: oneRun)
    }

    func repeatScalar(_ scalar: UInt32, count: UInt) {
        var remaining = max(count, 1)
        let capacity: UInt = 4096
        if !screen.pointee.main_display {
            let batches = (remaining - 1) / capacity + 1
            screen.pointee.terminal_revision.pointee &+= UInt64(remaining) &+ UInt64(batches)
            return
        }
        withUnsafeTemporaryAllocation(of: UInt32.self, capacity: Int(capacity)) { buffer in
            let source = buffer.baseAddress!
            source.initialize(repeating: scalar, count: Int(min(remaining, capacity)))
            while remaining > 0 {
                let count = Int(min(remaining, capacity))
                screen.pointee.terminal_revision.pointee &+= 1
                guard run(UnsafePointer(source), countOrScalar: count, flags: 0) == count else { break }
                remaining -= UInt(count)
            }
        }
    }

    /// A single print or decoder batch may cross many rows. The cursor is
    /// live; snapshot its coordinates for this IND or wrap transaction.
    func advanceLine(softWrap: Bool) -> Bool {
        let scroll = screen.pointee.scroll!
        scroll.pointee.grid.x = cursor.pointee.x
        scroll.pointee.grid.y = cursor.pointee.y
        return TerminalScroll(fields: .init(scroll)).run(softWrap ? .wrap : .index, count: 1)
    }

    func wrapLine() -> Bool {
        if advanceLine(softWrap: true) { return true }
        screen.pointee.failure.pointee = ActiveScreenCursor.CapacityStatus.outOfMemory.rawValue
        return false
    }

    func move(to column: Int) {
        let delta = column - Int(cursor.pointee.x)
        if delta != 0 { ActiveScreenCursor.step(cursor, by: Int32(delta)) }
    }

    @inline(__always)
    func print(_ cp: UInt32) -> Bool {
        if cp <= 255 && (!screen.pointee.cluster || cp != 0xa9 && cp != 0xae),
           !screen.pointee.insert, cursor.pointee.pending_wrap == 0, cursor.pointee.x < screen.pointee.right, direct {
            let target = cursor.pointee.page_cell!
            let template = pen
            if target.pointee & CellWord.pattern == template & CellWord.pattern {
                cursor.pointee.page_row.pointee |= EraseRowFlag.dirty
                target.pointee = template | UInt64(cp) << CellWord.contentShift
                screen.pointee.last_scalar = cp
                ActiveScreenCursor.step(cursor, by: 1)
                return true
            }
        }
        return printGeneral(cp)
    }

    @inline(never)
    private func printGeneral(_ cp: UInt32) -> Bool {
        if screen.pointee.cluster, cursor.pointee.x > 0, cp > 255 || cp == 0xa9 || cp == 0xae {
            switch continueCluster(cp) {
            case .separate: break
            case .handled: return true
            case .failed: return false
            }
        }
        let width = cp <= 255 ? 1 : UInt8(TerminalGrapheme.property(of: cp) & 3)
        if width == 0 { return combine(cp) }
        screen.pointee.last_scalar = cp
        typealias Flag = ScalarPrint.Flag
        var flags: UInt8 = screen.pointee.wrap ? Flag.wrap : 0
        if screen.pointee.insert { flags |= Flag.insert }
        if cursor.pointee.pending_wrap != 0 { flags |= Flag.pending }
        while true {
            let input = ScalarPrint.Input(codepoint: cp, width: width, flags: direct ? flags | Flag.direct : flags)
            let result = ScalarPrint.print(cell: cursor.pointee.page_cell, row: cursor.pointee.page_row, pen: pen,
                                           bounds: bounds, input: input)
            switch result.command {
            case .finished: break
            case .narrow: write(cp, width: 0)
            case .blank: write(0, width: 0)
            case .wide:
                write(cp, width: 1)
                ActiveScreenCursor.step(cursor, by: 1)
                write(0, width: 2)
            case .insert:
                screen.pointee.terminal_revision.pointee &+= 1
                screen.pointee.screen_revision.pointee &+= active.editLine(UInt8(ascii: "@"), count: UInt(width),
                                                                          left: screen.pointee.left, right: screen.pointee.right, protected: false)
                flags &= ~(Flag.pending | Flag.insert)
                continue
            case .wrap, .wrapBlank, .wrapHead:
                if result.command != .wrap {
                    write(0, width: result.command == .wrapHead ? 3 : 0)
                    flags &= ~Flag.insert
                }
                guard wrapLine() else { return false }
                flags = flags & ~Flag.pending | Flag.wrapped
                continue
            }
            move(to: result.column)
            if result.pending { cursor.pointee.pending_wrap = 1 }
            return true
        }
    }

    private func combine(_ cp: UInt32) -> Bool {
        let cell = cursor.pointee.page_cell!
        let target = ScalarPrint.combiningTarget(cell: cell, column: cursor.pointee.x,
            wrapsHere: screen.pointee.wrap && cursor.pointee.pending_wrap != 0, cluster: screen.pointee.cluster)
        guard target >= 0 else {
            if target == -1 { operations.pointee.invalid_combining!() }
            return true
        }
        if cp == 0xfe0e || cp == 0xfe0f {
            let base = UInt32((cell[-Int(target)] >> CellWord.contentShift) & 0x1fffff)
            if TerminalGrapheme.property(of: base) & (1 << 9) == 0 { return true }
        }
        return append(cp, at: Int(cursor.pointee.x) - Int(target))
    }

    func write(_ cp: UInt32, width: UInt8) {
        let value = ScreenCharset.consume(pen | UInt64(cp) << CellWord.contentShift | UInt64(width) << 42,
                                          register: screen.pointee.charset)
        let edit = ScalarCellWrite(cell: cursor.pointee.page_cell, row: cursor.pointee.page_row, value: value,
                                   hyperlink: cursor.pointee.hyperlink_id)
        if !edit.repairWidth, edit.hyperlink == 0, edit.cell.pointee & CellWord.hyperlink == 0,
           edit.cell.pointee & CellWord.contentTag != 1 {
            if CellWord.style(edit.cell.pointee) != CellWord.style(value) {
                edit.changeStyle(self.page.styles)
            }
            edit.store()
            return
        }

        let page = self.page
        let col = Int(cursor.pointee.x)
        let needPrevious = edit.repairWidth && cursor.pointee.y > 0 && col <= 1 &&
            (edit.cell.pointee & CellWord.wide != 1 << 42 || col < Int(screen.pointee.columns) - 1)
        let previous = needPrevious ? active.previousRow(1, lastCell: true) : nil
        let range = page.eraseRange(blank: active.blankCell, rows: 1, left: UInt16(col), end: UInt16(col + 1))
        let result = edit.apply(memory: page.base, range: range, previousTail: previous)
        screen.pointee.screen_revision.pointee &+= UInt64(result & 1)
        if result & 2 != 0 {
            let status = active.attachLink()
            if status != .success { operations.pointee.link_error!(context, status.rawValue) }
        }
    }

    func cell(at column: Int) -> ScalarGraphemeCell { active.graphemeCell(at: column) }

    func append(_ cp: UInt32, at column: Int) -> Bool {
        let status = active.appendGrapheme(cp, at: column, revision: screen.pointee.screen_revision)
        if status != .success { screen.pointee.failure.pointee = status.rawValue }
        return status == .success
    }
}

nonisolated extension ActiveScreenCursor {
    func graphemeCell(at column: Int) -> ScalarGraphemeCell {
        let target = cursor.pointee.page_cell + (column - Int(cursor.pointee.x))
        return .init(page: .init(page(pin)), cell: target, row: cursor.pointee.page_row)
    }

    func appendGrapheme(_ cp: UInt32, at column: Int, revision: UnsafeMutablePointer<UInt64>) -> CapacityStatus {
        revision.pointee &+= 1
        if graphemeCell(at: column).append(cp) { return .success }
        // A capacity change can replace the node and rebind the cursor. Only
        // the target column is valid across the allocation.
        let status = adjustPage(.graphemes, at: pin)
        guard status == .success else { return status }
        return graphemeCell(at: column).append(cp) ? .success : .graphemeRetryFailed
    }
}

nonisolated struct ScalarPage {
    let header: UnsafeMutablePointer<PhysicalPageHeader>
    init(_ header: UnsafeMutablePointer<PhysicalPageHeader>) { self.header = header }
    var base: UnsafeMutableRawPointer { header.pointee.memory.memory }
    var styles: PageStyleReferences {
        .init(items: base + Int(header.pointee.styles.items), ledger: header.pointer(to: \.styles.ledger)!)
    }
    var links: PageHyperlinkStorage {
        let items = (base + Int(header.pointee.hyperlink_set.items)).assumingMemoryBound(to: PhysicalHyperlinkItem.self)
        return .init(map: header.pointee.hyperlink_map, first_reference: items.pointer(to: \.metadata.references)!,
                     ledger: header.pointer(to: \.hyperlink_set.ledger)!, stride: MemoryLayout<PhysicalHyperlinkItem>.stride)
    }
    func eraseRange(blank: UInt64, rows: UInt16, left: UInt16, end: UInt16) -> ScreenEraseRange {
        .init(blank: blank, columns: header.pointee.size.cols, rows: rows, left: left, end: end,
              respect_protected: false, whole_rows: false, graphemes: header.pointee.grapheme_map, arena: arena,
              style_items: styles.items, style_ledger: styles.ledger, hyperlinks: links)
    }
    var arena: GraphemeArenaLayout {
        let arena = header.pointee.grapheme_alloc
        return .init(bitmap: arena.bitmap, chunks: arena.chunks, word_count: arena.bitmap_count,
                     search_start: header.pointer(to: \.grapheme_alloc.search_start)!)
    }
}

nonisolated struct ScalarGraphemeCell {
    let page: ScalarPage
    let cell, row: UnsafeMutablePointer<UInt64>
    var key: UInt32 { UInt32(UnsafeMutableRawPointer(cell) - page.base) }
    var graphemes: PageGraphemes { .init(base: page.base, layout: page.header.pointee.grapheme_map) }
    var suffix: UnsafeBufferPointer<UInt32> {
        let entry = graphemes.lookup(key)!
        return .init(start: (page.base + Int(entry.offset)).assumingMemoryBound(to: UInt32.self), count: entry.count)
    }
    func append(_ cp: UInt32) -> Bool { graphemes.append(key, row: row, codepoint: cp, arena: page.arena) == .success }
}
