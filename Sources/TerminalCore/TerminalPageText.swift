typealias PageReplacement = @convention(c) (UnsafeMutableRawPointer?, Int, UnsafeMutablePointer<UInt32>?, UnsafeMutablePointer<Int>?) -> UnsafePointer<UInt8>?

nonisolated struct PageTextOptions {
    var columns: UInt16
    var rows: UInt16
    var startX: UInt16 = 0
    var startY: UInt16 = 0
    var endX: UInt16 = .max
    var endY: UInt16 = .max
    var rectangle = false
    var unwrap = false
    var trim = true
    var trackPoints = false
    var previousPoint: UInt64 = 0
    var blankRows = 0
    var blankCells = 0
}

// Byte and coordinate batches share one cursor. A coordinate is the source
// cell of a byte, including all bytes in a combining sequence or replacement.
typealias PageTextSink = (UnsafePointer<UInt8>, UnsafePointer<UInt64>?, Int) -> Bool

nonisolated struct PageTextOutput {
    enum Failure: Error { case write }
    let write: PageTextSink
    let bytes: UnsafeMutableBufferPointer<UInt8>
    let points: UnsafeMutablePointer<UInt64>?
    var last: UInt64
    var count = 0

    mutating func flush() throws {
        if count > 0 && !write(bytes.baseAddress!, points, count) { throw Failure.write }
        count = 0
    }

    mutating func byte(_ value: UInt8, at point: UInt64) throws {
        if count == bytes.count { try flush() }
        bytes[count] = value
        points?[count] = point
        count += 1
        last = point
    }

    mutating func scalar(_ value: UInt32, at point: UInt64) throws {
        if value < 128 {
            try byte(UInt8(value), at: point)
            return
        }
        if bytes.count - count < 4 { try flush() }
        let cp: UInt32 = value > 0x10ffff || (0xd800...0xdfff).contains(value) ? 0xfffd : value
        let target = bytes.baseAddress! + count
        let length: Int
        if cp < 0x800 {
            target[0] = UInt8(0xc0 | (cp >> 6))
            length = 2
        } else if cp < 0x10000 {
            target[0] = UInt8(0xe0 | (cp >> 12))
            target[1] = UInt8(0x80 | (cp >> 6 & 63))
            length = 3
        } else {
            target[0] = UInt8(0xf0 | (cp >> 18))
            target[1] = UInt8(0x80 | (cp >> 12 & 63))
            target[2] = UInt8(0x80 | (cp >> 6 & 63))
            length = 4
        }
        target[length - 1] = UInt8(0x80 | (cp & 63))
        if let points { for i in 0..<length { points[count + i] = point } }
        last = point
        count += length
    }

    mutating func spaces(_ total: Int, before column: Int, row: Int, width: Int) throws {
        // Most gaps fit one row and one batch. Their points walk backwards
        // from the next printed cell, just as they do across a soft wrap.
        if total <= column && total <= bytes.count - count {
            (bytes.baseAddress! + count).update(repeating: 32, count: total)
            if let points {
                let previous = UInt64(row) << 32 | UInt64(column)
                for i in 0..<total { points[count + i] = previous - UInt64(i + 1) }
                last = previous - UInt64(total)
            }
            count += total
            return
        }
        var remaining = total
        var x = column, y = row
        while remaining > 0 {
            if count == bytes.count { try flush() }
            let amount = min(remaining, bytes.count - count)
            (bytes.baseAddress! + count).update(repeating: 32, count: amount)
            if let points {
                for i in 0..<amount {
                    if x > 0 { x -= 1 } else if y > 0 { y -= 1; x = width - 1 }
                    points[count + i] = UInt64(y) << 32 | UInt64(x)
                }
                last = points[count + amount - 1]
            }
            count += amount
            remaining -= amount
        }
    }

    @inline(__always)
    mutating func asciiGroup(_ chars: SIMD8<UInt8>, at first: UInt64) throws {
        if bytes.count - count < 8 { try flush() }
        UnsafeMutableRawPointer(bytes.baseAddress! + count).storeBytes(of: chars, as: SIMD8<UInt8>.self)
        if let points {
            let lanes = SIMD4<UInt64>(0, 1, 2, 3) &+ SIMD4(repeating: first)
            let target = UnsafeMutableRawPointer(points + count)
            target.storeBytes(of: lanes, as: SIMD4<UInt64>.self)
            (target + 32).storeBytes(of: lanes &+ SIMD4(repeating: 4), as: SIMD4<UInt64>.self)
        }
        last = first + 7
        count += 8
    }

    // Each lane must be ordinary printable ASCII. The full cell decoder
    // handles spaces, graphemes and wide spacers with their source positions.
    mutating func ascii(_ cells: UnsafePointer<UInt64>, from start: Int, to end: Int, row: Int) throws -> Int {
        var index = start
        let forbidden = SIMD8<UInt64>(repeating: CellWord.contentTag | CellWord.wide | (0x1fff80 << CellWord.contentShift))
        while index + 8 <= end {
            let words = UnsafeRawPointer(cells + index).loadUnaligned(as: SIMD8<UInt64>.self)
            guard unsafeBitCast(words & forbidden, to: SIMD16<UInt32>.self).max() == 0 else { break }
            let chars = SIMD8<UInt8>(truncatingIfNeeded: words &>> SIMD8<UInt64>(repeating: UInt64(CellWord.contentShift)))
            guard chars.min() > 32 else { break }
            try asciiGroup(chars, at: UInt64(row) << 32 | UInt64(index))
            index += 8
        }
        return index
    }

}

nonisolated struct TerminalPageText {
    let context: UnsafeMutableRawPointer
    let memory: UnsafeRawPointer
    let rows: UnsafePointer<UInt64>
    let ranges: UnsafePointer<UInt32>?
    let rangeCount: Int
    let graphemes: PageGraphemes
    let replacement: PageReplacement?

    func cells(in row: UInt64) -> UnsafePointer<UInt64> {
        (memory + Int(UInt32(truncatingIfNeeded: row))).assumingMemoryBound(to: UInt64.self)
    }

    private func scalar(_ cell: UInt64) -> UInt32 {
        cell & CellWord.contentTag < 2 ? UInt32(truncatingIfNeeded: cell >> CellWord.contentShift) & 0x1fffff : 0
    }

    private func width(_ cell: UInt64) -> UInt64 { (cell & CellWord.wide) >> 42 }

    private func emit(_ scalar: UInt32, at point: UInt64, to out: inout PageTextOutput) throws {
        if let ranges, let replacement {
            for index in (0..<rangeCount).reversed() where (ranges[2 * index] & 0x1fffff) <= scalar && scalar <= (ranges[2 * index + 1] & 0x1fffff) {
                var value: UInt32 = 0
                var count = 0
                if let bytes = replacement(context, index, &value, &count) {
                    for i in 0..<count { try out.byte(bytes[i], at: point) }
                } else {
                    try out.scalar(value, at: point)
                }
                return
            }
        }
        try out.scalar(scalar, at: point)
    }

    private func emitRow(_ cells: UnsafePointer<UInt64>, range: Range<Int>, row: Int,
                         options: inout PageTextOptions, out: inout PageTextOutput) throws {
        var index = range.lowerBound
        var nextVector = index
        while index < range.upperBound {
            let column = index
            let cell = cells[index]
            index += 1
            if width(cell) >= 2 { continue }
            let cp = scalar(cell)
            if cp == 0 || (cp == 32 && options.trim) {
                options.blankCells += 1
                // Terminals often leave whole runs of identically cleared
                // cells or explicitly written spaces between printed fields.
                while index < range.upperBound && cells[index] == cell {
                    options.blankCells += 1
                    index += 1
                }
                continue
            }
            if column >= nextVector && cp < 128 && cp > 32 && ranges == nil && options.blankCells == 0 && column + 8 <= range.upperBound {
                let next = try out.ascii(cells, from: column, to: range.upperBound, row: row)
                nextVector = next + 8
                if next > column { index = next; continue }
            }
            if options.blankCells > 0 {
                try out.spaces(options.blankCells, before: column, row: row, width: Int(options.columns))
                options.blankCells = 0
            }
            let point = UInt64(row) << 32 | UInt64(column)
            if ranges == nil { try out.scalar(cp, at: point) } else { try emit(cp, at: point, to: &out) }
            if cell & CellWord.contentTag == 1 {
                let key = UInt32(UnsafeRawPointer(cells + column) - memory)
                if let suffix = graphemes.lookup(key) {
                    let extra = (memory + Int(suffix.offset)).assumingMemoryBound(to: UInt32.self)
                    for index in 0..<suffix.count { try emit(extra[index] & 0x1fffff, at: point, to: &out) }
                }
            }
        }
    }

    @inline(__always)
    func selection(_ options: PageTextOptions) -> (rows: ClosedRange<Int>, endX: Int)? {
        let x = Int(options.startX), y = Int(options.startY)
        let columns = Int(options.columns), height = Int(options.rows)
        guard x < columns, y < height else { return nil }
        var endY = min(height - 1, Int(options.endY))
        var endX = min(columns - 1, Int(options.endX))
        guard y <= endY else { return nil }
        if options.unwrap && !options.rectangle && endY + 1 < height && width(cells(in: rows[endY])[endX]) == 3 {
            endY += 1
            endX = 0
        }
        return y == endY && x > endX ? nil : (y...endY, endX)
    }

    @inline(__always)
    func columns(_ cells: UnsafePointer<UInt64>, row: Int, selection: (rows: ClosedRange<Int>, endX: Int), options: PageTextOptions) -> Range<Int>? {
        var start = options.rectangle || row == selection.rows.lowerBound ? Int(options.startX) : 0
        let end = options.rectangle || row == selection.rows.upperBound ? selection.endX + 1 : Int(options.columns)
        if start > 0 {
            let edge = width(cells[start])
            if edge == 3 { return nil }
            if edge == 2 { start -= 1 }
        }
        return start <= end ? start..<end : nil
    }

    private func encode(_ options: inout PageTextOptions, _ out: inout PageTextOutput) throws {
        guard let selection = selection(options) else { return }
        for rowIndex in selection.rows {
            let row = rows[rowIndex], cells = cells(in: row)
            guard let range = columns(cells, row: rowIndex, selection: selection, options: options) else { continue }
            guard CellWord.hasText(cells, in: range) else {
                options.blankRows += 1
                continue
            }
            if options.blankRows > 0 {
                let previousRow = out.last >> 32
                try out.byte(10, at: out.last)
                for offset in 1..<options.blankRows { try out.byte(10, at: (previousRow + UInt64(offset)) << 32) }
            }
            options.blankRows = !options.unwrap || row & (1 << 32) == 0 ? 1 : 0
            if !options.unwrap || row & (1 << 33) == 0 { options.blankCells = 0 }
            try emitRow(cells, range: range, row: rowIndex, options: &options, out: &out)
        }
    }

    func format(_ options: inout PageTextOptions, trailingNewline: Bool = false, write: @escaping PageTextSink) -> Bool {
        PageTextOutput.stream(trackPoints: options.trackPoints, previousPoint: options.previousPoint, write: write) { output in
            try encode(&options, &output)
            if trailingNewline { try output.byte(10, at: output.last) }
        }
    }
}

nonisolated extension PageTextOutput {
    @inline(__always)
    static func stream(trackPoints: Bool, previousPoint: UInt64, write: @escaping PageTextSink,
                       body: (inout Self) throws -> Void) -> Bool {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 512) { bytes in
            withUnsafeTemporaryAllocation(of: UInt64.self, capacity: trackPoints ? bytes.count : 0) { points in
                var output = Self(write: write, bytes: bytes, points: trackPoints ? points.baseAddress : nil, last: previousPoint)
                do {
                    try body(&output)
                    try output.flush()
                    return true
                } catch {
                    return false
                }
            }
        }
    }
}
