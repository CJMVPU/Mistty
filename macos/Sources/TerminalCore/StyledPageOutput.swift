nonisolated extension PageTextOutput {
    mutating func append(_ source: UnsafePointer<UInt8>, count length: Int, at point: UInt64) throws {
        var offset = 0
        while offset < length {
            if count == bytes.count { try flush() }
            let n = min(length - offset, bytes.count - count)
            (bytes.baseAddress! + count).update(from: source + offset, count: n)
            if let points { (points + count).update(repeating: point, count: n) }
            count += n
            offset += n
            last = point
        }
    }

    mutating func literal(_ text: StaticString, at point: UInt64) throws {
        try append(text.utf8Start, count: text.utf8CodeUnitCount, at: point)
    }

    // A stable run can go straight to the byte sink. Any escape, link,
    // grapheme or style change returns to the scalar state machine.
    @inline(never)
    mutating func styledASCII(_ cells: UnsafePointer<UInt64>, from start: Int, end: Int, row: Int, style: Int, html: Bool) throws -> Int {
        let shape = CellWord.contentTag | CellWord.wide | UInt64(UInt16.max) << CellWord.styleShift
        let mask = SIMD8<UInt64>(repeating: shape | 0x1fff80 << CellWord.contentShift | (html ? CellWord.hyperlink : 0))
        let expected = SIMD8<UInt64>(repeating: UInt64(style) << CellWord.styleShift)
        var column = start
        let shapeWord = mask[0]
        let pattern = expected[0]
        while column < end {
            if column + 8 <= end {
                let words = UnsafeRawPointer(cells + column).loadUnaligned(as: SIMD8<UInt64>.self)
                if unsafeBitCast((words & mask) ^ expected, to: SIMD16<UInt32>.self).max() == 0 {
                    let group = SIMD8<UInt8>(truncatingIfNeeded: words &>> SIMD8(repeating: UInt64(CellWord.contentShift)))
                    if group.min() != 0 && (!html || !Self.hasEscape(in: group)) {
                        try asciiGroup(group, at: UInt64(row) << 32 | UInt64(column))
                        column += 8
                        continue
                    }
                }
            }
            // A short stable prefix before a style change, wide glyph or
            // entity still belongs to this run. Store its bytes together.
            if count == bytes.count { try flush() }
            let limit = min(8, end - column, bytes.count - count)
            let first = UInt64(row) << 32 | UInt64(column)
            var n = 0
            while n < limit {
                let word = cells[column + n]
                if word & shapeWord != pattern { break }
                let ch = UInt8(truncatingIfNeeded: word >> CellWord.contentShift)
                // Bits 34, 38, 39, 60 and 62 mark characters with HTML entities.
                if ch == 0 || (html && ch < 64 && (UInt64(0x500000c400000000) & (1 << ch)) != 0) { break }
                bytes.baseAddress![count + n] = ch
                points?[count + n] = first + UInt64(n)
                n += 1
            }
            if n > 0 { last = first + UInt64(n - 1) }
            count += n
            column += n
            if n < limit { break }
        }
        return column
    }

    @inline(__always)
    private static func hasEscape(in bytes: SIMD8<UInt8>) -> Bool {
        let word = unsafeBitCast(bytes, to: UInt64.self)
        let quote = word ^ 0x2222222222222222
        let amp = (word & 0xfefefefefefefefe) ^ 0x2626262626262626
        let angle = (word & 0xfdfdfdfdfdfdfdfd) ^ 0x3c3c3c3c3c3c3c3c
        let ones: UInt64 = 0x0101010101010101
        return (((quote &- ones) & ~quote) | ((amp &- ones) & ~amp) | ((angle &- ones) & ~angle)) & 0x8080808080808080 != 0
    }

    mutating func htmlScalar(_ value: UInt32, at point: UInt64) throws {
        switch value {
        case 34: try literal("&quot;", at: point)
        case 38: try literal("&amp;", at: point)
        case 39: try literal("&#39;", at: point)
        case 60: try literal("&lt;", at: point)
        case 62: try literal("&gt;", at: point)
        case 0..<128: try byte(UInt8(value), at: point)
        default:
            if bytes.count - count < 10 { try flush() }
            let start = count
            var entity = TerminalReportWriter(bytes: .init(rebasing: bytes[count...]))
            entity.literal("&#")
            entity.decimal(Int64(value))
            entity.append(59)
            count += entity.count
            if let points { (points + start).update(repeating: point, count: entity.count) }
            last = point
        }
    }

    mutating func hexRGB(_ rgb: UInt32, separator: UInt8?, at point: UInt64) throws {
        for shift in [0, 8, 16] {
            if shift != 0, let separator { try byte(separator, at: point) }
            let component = UInt8(truncatingIfNeeded: rgb >> shift)
            let high = component >> 4, low = component & 15
            try byte(high < 10 ? high + 48 : high + 87, at: point)
            try byte(low < 10 ? low + 48 : low + 87, at: point)
        }
    }
}

// Interned styles commonly recur on every line of a command's output.
// Store complete opening sequences so a point map shares the encoding work.
nonisolated struct PageExportStyleCache {
    let storage: UnsafeMutablePointer<UInt8>
    private var keys = SIMD4<UInt64>(repeating: .max)
    private var lengths = SIMD4<UInt16>(repeating: 0)
    static let slotSize = 384
    static let capacity = 4 * slotSize

    init(storage: UnsafeMutablePointer<UInt8>) { self.storage = storage }

    mutating func open(_ style: TerminalExportStyle, id: Int, page: TerminalStyledPage, point: UInt64, out: inout PageTextOutput) throws {
        let key = id >= 0 ? UInt64(id) : (1 << 32) | style.background
        let slot = Int(truncatingIfNeeded: (id >= 0 ? key : key >> 8) & 3)
        let bytes = storage + slot * Self.slotSize
        if keys[slot] != key {
            var report = TerminalReportWriter(bytes: .init(start: bytes, count: Self.slotSize))
            if page.html {
                report.literal("<div style=\"display: inline;")
                style.css(into: &report, palette: page.palette)
                report.literal("\">")
            } else {
                style.vt(into: &report, palette: page.palette)
            }
            keys[slot] = key
            lengths[slot] = UInt16(report.count)
        }
        try out.append(bytes, count: Int(lengths[slot]), at: point)
    }
}
