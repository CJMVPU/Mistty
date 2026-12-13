// Each row is borrowed from the live screen. A wrap or scalar print may
// resize or replace its page; only the renewed borrow is used afterwards.
nonisolated struct ScreenPrintSlice {
    let writer: TerminalScalarWriter
    var row: PrintRow
    let cluster: Bool
    let unicode: Bool
    var failed = false

    init(_ writer: TerminalScalarWriter, cluster: Bool, unicode: Bool) {
        self.writer = writer
        row = PrintRow(writer)
        self.cluster = cluster
        self.unicode = unicode && !ScreenCharset.needsMapping(row.charset)
    }

    mutating func run(_ source: UnsafePointer<UInt32>, count: Int, fastOnly: Bool) -> Int {
        var first = 0
        if !fastOnly && !ScreenCharset.needsMapping(row.charset) {
            while first < count {
                if row.pendingWrap {
                    let cp = source[first]
                    guard cp >= 16 && cp <= 255 && (!cluster || cp != 0xa9 && cp != 0xae) else { break }
                    if !resume(nil) { return first }
                }
                let n = writeInRow(source + first, count: count - first)
                if n == 0 { break }
                first += n
            }
        }
        let written = first == count ? first : first + write(source + first, count: count - first, fastOnly: fastOnly)
        if !failed { row.publish(writer) }
        return written
    }

    private mutating func resume(_ scalar: UInt32?) -> Bool {
        row.publish(writer)
        if let scalar {
            writer.screen.pointee.terminal_revision.pointee &+= 1
            failed = !writer.print(scalar)
        } else {
            failed = !writer.wrapLine()
        }
        if !failed { row = PrintRow(writer) }
        return !failed
    }

    @inline(never)
    mutating func write(_ source: UnsafePointer<UInt32>, count: Int, fastOnly: Bool) -> Int {
        var index = 0
        while index < count {
            let input = source + index
            let width = firstWidth(input.pointee)
            if width != 0 {
                let run = runLength(input, count: count - index, width: width)
                let printed = fill(input, count: run, width: width)
                if printed < 0 { return index }
                index += printed
                if fastOnly { return index }
                if printed > 0 { continue }
            }
            if fastOnly || !resume(source[index]) { break }
            index += 1
        }
        return index
    }

    @inline(__always)
    private func properties(_ scalar: UInt32) -> UInt16 {
        TerminalGrapheme.property(of: scalar)
    }

    @inline(__always)
    private func separates(_ previous: UInt16, _ next: UInt16) -> Bool {
        TerminalGrapheme.boundary(previous, next) & 1 != 0
    }

    private func firstWidth(_ scalar: UInt32) -> Int {
        if scalar <= 255 { return scalar >= 16 && (!cluster || scalar != 0xa9 && scalar != 0xae) ? 1 : 0 }
        guard unicode, scalar != 0x10eeee else { return 0 }
        let property = properties(scalar)
        if cluster {
            if row.pendingWrap { return 0 }
            let column = Int(row.column)
            if column > 0 {
                let cells = row.cells
                let left = cells[column - 1]
                let cell = left & CellWord.wide == 2 << 42 ? cells[column - 2] : left
                let tag = cell & CellWord.contentTag
                let previous = UInt32((cell >> CellWord.contentShift) & 0x1fffff)
                if tag < 2 && previous != 0, tag == 1 || !separates(properties(previous), property) { return 0 }
            }
        }
        return Int(property & 3)
    }

    private func runLength(_ source: UnsafePointer<UInt32>, count: Int, width: Int) -> Int {
        var index = 1
        if width == 1 {
            while index + 4 <= count {
                let v = UnsafeRawPointer(source + index).loadUnaligned(as: SIMD4<UInt32>.self)
                var valid = (v .>= 16) .& (v .<= 255)
                if cluster { valid = valid .& (v .!= 0xa9) .& (v .!= 0xae) }
                if !all(valid) { break }
                index += 4
            }
        }
        while index < count {
            let cp = source[index]
            if cp <= 255 {
                if width != 1 || cp < 16 || cluster && (cp == 0xa9 || cp == 0xae) { break }
            } else {
                guard unicode, cp != 0x10eeee else { break }
                let property = properties(cp)
                if Int(property & 3) != width || cluster && !separates(properties(source[index - 1]), property) { break }
            }
            index += 1
        }
        return index
    }

    // A redraw usually supplies a short label inside a run of equal cells on
    // one row. This entry can return without setting up the wrap/scalar loop.
    @inline(__always)
    mutating func writeInRow(_ source: UnsafePointer<UInt32>, count: Int) -> Int {
        guard source.pointee <= 255, !row.pendingWrap, !ScreenCharset.needsMapping(row.charset) else { return 0 }
        let column = Int(row.column), right = rightLimit(column)
        let limit = min(count, right - column)
        let pen = row.cellTemplate
        let cells = row.cells + column
        let pattern = cells.pointee & CellWord.pattern
        guard !CellWord.requiresCleanup(pattern) else { return 0 }
        let written = writeNarrowCells(cells, source, limit, pen, pattern, clustered: cluster)
        if written > 0 {
            let oldStyle = CellWord.style(pattern), newStyle = CellWord.style(pen)
            if oldStyle != newStyle {
                let ledger = row.styleLedger
                PageStyleReferences(items: row.styleItems, ledger: ledger).transfer(from: oldStyle, to: newStyle, count: UInt16(written))
            }
            advance(cells: written, last: source[written - 1], column: column, right: right, pen: pen)
        }
        return written
    }

    @inline(__always)
    private func rightLimit(_ column: Int) -> Int {
        column > Int(row.right) ? Int(row.columns) : Int(row.right) + 1
    }

    @inline(__always)
    private mutating func advance(cells: Int, last: UInt32, column: Int, right: Int, pen: UInt64) {
        row.header.pointee |= EraseRowFlag.dirty | (CellWord.style(pen) == 0 ? 0 : EraseRowFlag.styled)
        row.lastScalar = last
        row.pendingWrap = column + cells == right
        row.column = UInt16(column + cells - (row.pendingWrap ? 1 : 0))
    }

    private mutating func fill(_ source: UnsafePointer<UInt32>, count: Int, width: Int) -> Int {
        var printed = 0
        while printed < count {
            if row.pendingWrap, !resume(nil) { return -1 }
            let column = Int(row.column)
            let right = rightLimit(column)
            if width == 2 && right - Int(row.left) <= 1 { break }
            let available = right - column
            let cells = row.cells + column
            let header = row.header
            let pen = row.cellTemplate
            let style = UInt64(CellWord.style(pen)) << CellWord.styleShift
            let flags = EraseRowFlag.dirty | (style == 0 ? 0 : EraseRowFlag.styled)
            if width == 2 && available == 1 {
                guard cells.pointee & CellWord.pattern == style else { break }
                if right == Int(row.columns) {
                    cells.pointee = pen | (3 << 42)
                    header.pointee |= 1 << 32
                } else {
                    cells.pointee = pen
                }
                header.pointee |= flags
                if !resume(nil) { return -1 }
                continue
            }
            let requested = min(available / width, count - printed) * width
            let wide = width == 2
            let written = fillScreenCells(cells, source + printed, requested, wide ? pen | (1 << 42) : pen,
                                          wide ? pen | (2 << 42) : 0, ScreenCharset.active(row.charset),
                                          row.styleItems, row.styleLedger)
            if written > 0 {
                printed += written / width
                advance(cells: written, last: source[printed - 1], column: column, right: right, pen: pen)
            }
            if written < requested { break }
        }
        return printed
    }
}

nonisolated struct PrintRow {
    let header, cells: UnsafeMutablePointer<UInt64>
    let styleItems: UnsafeMutableRawPointer
    let styleLedger: UnsafeMutablePointer<PageReferenceLedger>
    let cellTemplate: UInt64
    let columns, left, right, charset: UInt16
    var column: UInt16
    var pendingWrap: Bool
    var lastScalar: UInt32?

    init(_ writer: TerminalScalarWriter) {
        let cursor = writer.cursor.pointee
        let styles = writer.page.styles
        header = cursor.page_row
        cells = cursor.page_cell - Int(cursor.x)
        styleItems = styles.items
        styleLedger = styles.ledger
        cellTemplate = writer.pen
        column = cursor.x
        columns = writer.screen.pointee.columns
        left = writer.screen.pointee.left
        right = writer.screen.pointee.right
        charset = writer.screen.pointee.charset.pointee
        pendingWrap = cursor.pending_wrap != 0
    }

    func publish(_ writer: TerminalScalarWriter) {
        if let lastScalar { writer.screen.pointee.last_scalar = lastScalar }
        writer.move(to: Int(column))
        writer.cursor.pointee.pending_wrap = pendingWrap ? 1 : 0
    }
}
