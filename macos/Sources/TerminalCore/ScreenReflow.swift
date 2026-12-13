// PageList verifies packed cell and row fields at compile time. Registered
// pin slots keep their addresses while their rows move into the staged chain.
private nonisolated enum ReflowCell {
    static let scalar: UInt64 = 0x1fffff << CellWord.contentShift
    static let placeholder: UInt64 = 0x10eeee << CellWord.contentShift
    static let wide: UInt64 = 1 << 42
    static let tail: UInt64 = 2 << 42
    static let head: UInt64 = 3 << 42

    static func extent(_ cells: UnsafePointer<UInt64>, count: Int, flags: UInt32) -> Int {
        if flags & 1 != 0 { return count }
        let end = CellWord.contentEnd(cells, count: count)
        return max(end, flags & 2 != 0 ? 1 : 0)
    }

    static func run(_ cells: UnsafePointer<UInt64>, limit: Int) -> Int {
        let word = cells.pointee
        let tag = word & CellWord.contentTag
        let narrow = word & (CellWord.pattern & ~CellWord.wide)
        if tag < 2 {
            if tag != 0 || word & CellWord.hyperlink != 0 { return 0 }
            if word & CellWord.wide != 0 && word & CellWord.wide != wide { return 0 }
        } else if CellWord.style(word) != 0 { return 0 }

        let shapeMask = SIMD8<UInt64>(repeating: CellWord.pattern)
        let scalarMask = SIMD8<UInt64>(repeating: scalar)
        let expected = SIMD8<UInt64>(repeating: narrow)
        // Background colors cannot contain a placeholder. An impossible
        // marker keeps the same vector loop for both cell shapes.
        let marker = SIMD8<UInt64>(repeating: tag == 0 ? placeholder : .max)
        var index = 0
        while index < limit {
            while index <= limit - 8 {
                let group = UnsafeRawPointer(cells + index).loadUnaligned(as: SIMD8<UInt64>.self)
                var differences = (group & shapeMask) ^ expected
                differences.replace(with: SIMD8(repeating: .max), where: (group & scalarMask) .== marker)
                // AArch64 has a horizontal maximum for 32-bit lanes.
                if unsafeBitCast(differences, to: SIMD16<UInt32>.self).max() != 0 { break }
                index += 8
            }
            while index < limit {
                let current = cells[index]
                let shape = current & CellWord.pattern
                if shape == narrow {
                    if tag == 0 && current & scalar == placeholder { return index }
                    index += 1
                } else if index + 1 < limit, shape == narrow | wide,
                          cells[index + 1] & CellWord.pattern == narrow | tail {
                    index += 2
                    break
                } else {
                    return index
                }
            }
        }
        return index
    }
}

nonisolated struct ReflowRow {
    let writer: UnsafeMutablePointer<ReflowWriter>
    let source: UnsafeMutablePointer<ReflowSource>
    let index: UInt16
    let pinCount: Int
    let header: UInt64
    let cells: UnsafePointer<UInt64>

    private static let wrap: UInt64 = 1 << 32
    private static let continuation: UInt64 = 1 << 33
    private static let prompt: UInt64 = 3 << 37
    private static let resourceFields = CellWord.contentTag | CellWord.hyperlink | UInt64(UInt16.max) << CellWord.styleShift

    // The preserved cursor extends the row after ordinary pins have been
    // clamped. Changing that order can create extra trailing blank rows.
    private func extent() -> (count: Int, pinned: Bool) {
        let flags: UInt32 = (header & Self.wrap == 0 ? 0 : 1) | (header & Self.prompt == 0 ? 0 : 2)
        var end = ReflowCell.extent(cells, count: Int(source.pointee.width), flags: flags)
        var cursorEnd = 0
        var pinned = false
        for slot in 0..<pinCount {
            let pin = source.pointee.pins[slot]!
            guard pin.pointee.node == UnsafeMutableRawPointer(source.pointee.node), pin.pointee.y == index else { continue }
            pinned = true
            var column = Int(pin.pointee.x)
            if pin == source.pointee.cursor {
                cursorEnd = column + 1
                continue
            }
            if column >= end {
                column = min(column, Int(writer.pointee.width - writer.pointee.x) - 1)
                pin.pointee.x = UInt16(column)
            }
            end = max(end, column + 1)
        }
        return (max(end, cursorEnd), pinned)
    }

    private func movePins(start: Int, count: Int, dest: UInt16, linear: Bool) {
        for slot in 0..<pinCount {
            let pin = source.pointee.pins[slot]!
            guard pin.pointee.node == UnsafeMutableRawPointer(source.pointee.node), pin.pointee.y == index else { continue }
            let column = Int(pin.pointee.x)
            guard column >= start && column < start + count else { continue }
            pin.pointee.node = UnsafeMutableRawPointer(writer.pointee.node)
            pin.pointee.y = writer.pointee.y
            pin.pointee.x = linear ? dest + UInt16(column - start) : dest
        }
    }

    private mutating func scroll() -> Bool {
        let nextTotal = writer.pointee.total + 1
        defer { writer.pointee.total = nextTotal }
        if writer.pointee.y == writer.pointee.capacity - 1 {
            return appendPage()
        }
        writer.pointee.rows.pointee += 1
        writer.pointee.y += 1
        let row = writer.pointee.row + 1
        writer.pointee.row = row
        writer.pointee.cell = (writer.pointee.memory + Int(UInt32(truncatingIfNeeded: row.pointee))).assumingMemoryBound(to: UInt64.self)
        writer.pointee.x = 0
        writer.pointee.pending = false
        return true
    }

    @inline(__always)
    private func advance(_ count: Int) {
        let next = Int(writer.pointee.x) + count
        let full = next == Int(writer.pointee.width)
        writer.pointee.pending = full
        writer.pointee.cell += count - (full ? 1 : 0)
        writer.pointee.x = UInt16(next - (full ? 1 : 0))
    }

    private func inheritPrompt() {
        let row = writer.pointee.row
        row.pointee = (row.pointee & ~Self.prompt) | (header & Self.prompt)
    }

    // Only page-owned graphemes, links, and styles can allocate. A failed
    // attempt leaves a valid partial cell that can be moved with its row.
    private mutating func writeScalar(_ position: UnsafePointer<UInt64>) -> Bool {
        let word = position.pointee
        if word & CellWord.contentTag >= 2 {
            writer.pointee.cell.pointee = word
        } else {
            writer.pointee.cell.pointee = word & ~Self.resourceFields
            if word & ReflowCell.scalar == ReflowCell.placeholder { writer.pointee.row.pointee |= EraseRowFlag.placeholder }
            if word & Self.resourceFields != 0 {
                do {
                    try transfer(position, word: word)
                } catch {
                    switch error {
                    case .discard: break
                    case .outOfMemory: return false
                    }
                }
            }
        }
        advance(1)
        return true
    }

    private func runLength(start: Int, limit: Int) -> Int {
        if header & (EraseRowFlag.grapheme | EraseRowFlag.hyperlink | EraseRowFlag.placeholder) == 0, writer.pointee.width > 1 {
            // Only the far edge can split a valid wide pair. A source spacer
            // head is always the last cell in its row.
            let last = cells[start + limit - 1] & CellWord.wide
            return last == ReflowCell.wide || last == ReflowCell.head ? limit - 1 : limit
        }
        return ReflowCell.run(cells + start, limit: limit)
    }

    private mutating func copyRun(start: Int, count: Int, pinned: Bool) -> Bool {
        let column = writer.pointee.x
        var copied = 0
        if !pinned {
            let styles = source.pointee.styles
            copied = Int(styles.copyRun(cells + start, writer.pointee.cell, UInt16(count), writer.pointee.row, &source.pointee.styleIDs))
            if copied > 0 { advance(copied) }
        }
        for offset in copied..<count {
            guard writeScalar(cells + start + offset) else {
                if pinned { movePins(start: start, count: offset + 1, dest: column, linear: true) }
                return false
            }
        }
        if pinned { movePins(start: start, count: count, dest: column, linear: true) }
        return true
    }

    mutating func write() -> Bool {
        let (end, pinned) = extent()
        if end == 0 {
            if header & Self.continuation == 0 { writer.pointee.deferred += 1 }
            return true
        }
        while writer.pointee.deferred > 0 {
            guard scroll() else { return false }
            writer.pointee.deferred -= 1
        }
        inheritPrompt()
        var start = 0
        while start < end {
            if writer.pointee.pending {
                writer.pointee.row.pointee |= Self.wrap
                guard scroll() else { return false }
                inheritPrompt()
                writer.pointee.row.pointee |= Self.continuation
            }
            let column = writer.pointee.x
            let width = writer.pointee.width
            let count = runLength(start: start, limit: min(end - start, Int(width - column)))
            if count > 0 {
                if !pinned && header & EraseRowFlag.styled == 0 {
                    UnsafeMutableRawPointer(writer.pointee.cell).copyMemory(from: cells + start, byteCount: count * 8)
                    advance(count)
                } else if !copyRun(start: start, count: count, pinned: pinned) {
                    return false
                }
                start += count
                continue
            }
            let word = cells[start]
            let wide = word & CellWord.wide
            var consumed = 1
            if word & CellWord.contentTag < 2, wide == ReflowCell.wide, width == 1 {
                writer.pointee.cell.pointee &= ~(0xffffff << CellWord.contentShift | CellWord.wide)
                advance(1)
                consumed = 2
            } else if word & CellWord.contentTag < 2, wide == ReflowCell.wide, column == width - 1 {
                writer.pointee.cell.pointee = ReflowCell.head
                advance(1)
                consumed = 0
            } else if word & CellWord.contentTag >= 2 || (wide != ReflowCell.head && (wide != ReflowCell.tail || width != 1)) {
                let success = writeScalar(cells + start)
                if !success {
                    if pinned { movePins(start: start, count: 1, dest: column, linear: false) }
                    return false
                }
            }
            if pinned { movePins(start: start, count: max(1, consumed), dest: column, linear: false) }
            start += consumed
        }
        if header & Self.wrap == 0 { writer.pointee.deferred += 1 }
        return true
    }
}

nonisolated extension ReflowRow {
    static func writePage(_ writer: UnsafeMutablePointer<ReflowWriter>, source: UnsafeMutablePointer<ReflowSource>) -> Bool {
        // Only pins that still point into this source can move out of it.
        let pins = source.pointee.pins
        let pinCount = pins.contains { $0!.pointee.node == UnsafeMutableRawPointer(source.pointee.node) } ? pins.count : 0
        let rows = source.pointee.input.headers!, memory = source.pointee.input.memory!
        for index in 0..<source.pointee.height {
            let header = rows[Int(index)]
            let cells = (memory + Int(UInt32(truncatingIfNeeded: header))).assumingMemoryBound(to: UInt64.self)
            var row = ReflowRow(writer: writer, source: source, index: index, pinCount: pinCount, header: header, cells: UnsafePointer(cells))
            guard row.write() else { return false }
        }
        return true
    }
}
