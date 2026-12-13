import CoreText
import Foundation

nonisolated enum CoreTextFontMetrics {
    // Big-endian sfnt records. Check the entire versioned header before reading
    // fields, so a truncated table falls back to the next source of metrics.
    struct Table {
        let data: CFData

        init?(_ data: CFData?, minimum: Int) {
            guard let data, CFDataGetLength(data) >= minimum else { return nil }
            self.data = data
        }

        static func data(_ font: CTFont, _ tag: String) -> CFData? {
            let value = tag.utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            return CTFontCopyTable(font, value, [])
        }

        func word(_ index: Int) -> UInt16 {
            let p = CFDataGetBytePtr(data)!
            return UInt16(p[index]) << 8 | UInt16(p[index + 1])
        }

        func signed(_ index: Int) -> Double { Double(Int16(bitPattern: word(index))) }

        static func os2(_ data: CFData?) -> Table? {
            guard let table = Table(data, minimum: 2) else { return nil }
            let lengths = [78, 86, 96, 96, 96, 100]
            let version = Int(table.word(0))
            guard version < lengths.count, CFDataGetLength(table.data) >= lengths[version] else { return nil }
            return table
        }
    }

    private static let printableASCII = Array(UInt16(32)...UInt16(126))

    static func vertical(_ font: CTFont, _ horizontal: Table?, _ os2: Table?, _ scale: Double) -> (Double, Double, Double) {
        guard let horizontal else { return (CTFontGetAscent(font), -CTFontGetDescent(font), CTFontGetLeading(font)) }
        let hhea = (horizontal.signed(4) * scale, horizontal.signed(6) * scale, horizontal.signed(8) * scale)
        guard let os2 else { return hhea }
        let typo = (os2.signed(68) * scale, os2.signed(70) * scale, os2.signed(72) * scale)
        if os2.word(62) & 0x80 != 0 { return typo }
        if hhea.0 != 0 || hhea.1 != 0 { return hhea }
        if typo.0 != 0 || typo.1 != 0 { return typo }
        return (Double(os2.word(74)) * scale, -Double(os2.word(76)) * scale, 0)
    }

    private static func stroke(_ table: Table?, _ position: Int, _ thickness: Int, _ scale: Double) -> (Double, Double) {
        guard let table else { return (.nan, .nan) }
        let top = table.signed(position), width = table.signed(thickness)
        return (width == 0 && top == 0 ? .nan : top * scale, width == 0 ? .nan : width * scale)
    }

    private static func ascii(_ font: CTFont) -> (Double, Double) {
        let count = printableASCII.count
        return withUnsafeTemporaryAllocation(of: CGGlyph.self, capacity: count) { glyphs in
            _ = CTFontGetGlyphsForCharacters(font, printableASCII, glyphs.baseAddress!, count)
            let box = CTFontGetBoundingRectsForGlyphs(font, .horizontal, glyphs.baseAddress!, nil, count)
            return withUnsafeTemporaryAllocation(of: CGSize.self, capacity: count) { advances in
                _ = CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs.baseAddress!, advances.baseAddress, count)
                return (advances.reduce(0) { max($0, $1.width) }, box.size.height)
            }
        }
    }

    private static func ideographWidth(_ font: CTFont) -> Double {
        var water: UniChar = 0x6C34, glyph: CGGlyph = 0
        guard CTFontGetGlyphsForCharacters(font, &water, &glyph, 1) else { return .nan }
        let advance = CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, nil, 1)
        let bounds = CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyph, nil, 1)
        // Patched CJK faces may declare a half-width advance for full-width ink.
        return bounds.size.width > advance ? .nan : advance
    }

    static func measure(_ font: CTFont) -> FontFaceMetrics {
        // Bitmap-only macOS fonts may carry the same header under 'bhed'.
        let head = Table(Table.data(font, "head") ?? Table.data(font, "bhed"), minimum: 54)
        let em = CTFontGetSize(font)
        let scale = em / (head.map { Double($0.word(18)) } ?? Double(CTFontGetUnitsPerEm(font)))
        let os2 = Table.os2(Table.data(font, "OS/2"))
        let (ascent, descent, gap) = vertical(font, Table(Table.data(font, "hhea"), minimum: 36), os2, scale)
        let (underline, underlineWidth) = stroke(Table(Table.data(font, "post"), minimum: 32), 8, 10, scale)
        let (strike, strikeWidth) = stroke(os2, 28, 26, scale)
        let heights = os2.flatMap { $0.word(0) >= 2 ? $0 : nil }
        let (width, height) = ascii(font)
        return FontFaceMetrics(px_per_em: em, cell_width: width, ascent: ascent, descent: descent, line_gap: gap,
                               underline_position: underline, underline_thickness: underlineWidth,
                               strikethrough_position: strike, strikethrough_thickness: strikeWidth,
                               cap_height: heights.map { $0.signed(88) * scale } ?? CTFontGetCapHeight(font),
                               ex_height: heights.map { $0.signed(86) * scale } ?? CTFontGetXHeight(font),
                               ascii_height: height, ic_width: ideographWidth(font))
    }
}
