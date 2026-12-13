// The packed cell template carries protection, semantic content, style and width.
nonisolated enum CellWord {
    static let contentShift = 2
    static let styleShift = 26
    static let contentTag: UInt64 = 3
    static let wide: UInt64 = 3 << 42
    static let hyperlink: UInt64 = 1 << 45
    static let pattern: UInt64 = contentTag | (0xffff << styleShift) | wide | hyperlink

    static func hasText(_ cells: UnsafePointer<UInt64>, in range: Range<Int>) -> Bool {
        var index = range.lowerBound
        let payload = SIMD8<UInt64>(repeating: 0x1fffff << CellWord.contentShift)
        while index + 8 <= range.upperBound {
            let words = UnsafeRawPointer(cells + index).loadUnaligned(as: SIMD8<UInt64>.self)
            if any(((words & SIMD8(repeating: 2)) .== .zero) .& ((words & payload) .!= .zero)) { return true }
            index += 8
        }
        return (index..<range.upperBound).contains { cells[$0] & 2 == 0 && cells[$0] & (0x1fffff << contentShift) != 0 }
    }

    // Includes blank backgrounds and wide spacers. A style or protection bit
    // by itself does not extend the row's printable contents.
    static func contentEnd(_ cells: UnsafePointer<UInt64>, count: Int) -> Int {
        let scalar: UInt64 = 0x1fffff << contentShift
        var end = count
        let mask = SIMD4<UInt64>(repeating: scalar | CellWord.wide | 2)
        while end >= 4 {
            let group = UnsafeRawPointer(cells + (end - 4)).loadUnaligned(as: SIMD4<UInt64>.self)
            if unsafeBitCast(group & mask, to: SIMD8<UInt32>.self).max() != 0 { break }
            end -= 4
        }
        while end > 0 {
            let cell = cells[end - 1]
            if cell & (scalar | CellWord.wide | 2) != 0 { break }
            end -= 1
        }
        return end
    }

    static func requiresCleanup(_ word: UInt64) -> Bool {
        word & (wide | hyperlink) != 0 || word & contentTag == 1
    }

    static func style(_ word: UInt64) -> UInt16 {
        UInt16(truncatingIfNeeded: word >> styleShift)
    }
}

private nonisolated func matchingCells(
    _ cells: UnsafePointer<UInt64>, from start: Int, limit: Int, pattern: UInt64
) -> Int {
    let mask = SIMD4<UInt64>(repeating: CellWord.pattern)
    let target = SIMD4<UInt64>(repeating: pattern)
    var index = start
    while index + 4 <= limit {
        let words = UnsafeRawPointer(cells + index).loadUnaligned(as: SIMD4<UInt64>.self)
        if words & mask != target { break }
        index += 4
    }
    while index < limit, cells[index] & CellWord.pattern == pattern { index += 1 }
    return index
}

// Inspect and overwrite in the same pass. Plain output normally owns a
// complete run, so its cell cache lines need only be visited once.
private nonisolated func writeMatchingNarrow(
    _ cells: UnsafeMutablePointer<UInt64>, _ source: UnsafePointer<UInt32>, _ limit: Int,
    _ template: UInt64, _ pattern: UInt64, _ charset: ScreenCharset.Mapping
) -> Int {
    if charset == .special {
        return writeNarrowCells(cells, source, limit, template, pattern, clustered: nil, decGraphics: true)
    }
    var index = 0
    if charset != .utf8 && charset != .ascii {
        while index < limit, cells[index] & CellWord.pattern == pattern {
            cells[index] = template | UInt64(charset.translate(source[index])) << CellWord.contentShift
            index += 1
        }
        return index
    }
    return writeNarrowCells(cells, source, limit, template, pattern, clustered: nil)
}

// A non-nil clustering flag validates the Latin-1 source while checking and
// overwriting the destination, so common in-row text needs one pass.
@inline(__always)
nonisolated func writeNarrowCells(
    _ cells: UnsafeMutablePointer<UInt64>, _ source: UnsafePointer<UInt32>, _ limit: Int,
    _ template: UInt64, _ pattern: UInt64, clustered: Bool?, decGraphics: Bool = false
) -> Int {
    var index = 0
    let pen = SIMD4<UInt64>(repeating: template)
    let mask = SIMD4<UInt64>(repeating: CellWord.pattern)
    let expected = SIMD4<UInt64>(repeating: pattern)
    let shift = SIMD4<UInt64>(repeating: UInt64(CellWord.contentShift))
    while index + 4 <= limit {
        let destination = UnsafeMutableRawPointer(cells + index)
        if destination.loadUnaligned(as: SIMD4<UInt64>.self) & mask != expected { break }
        var scalars = UnsafeRawPointer(source + index).loadUnaligned(as: SIMD4<UInt32>.self)
        if let clustered {
            var eligible = (scalars .>= 16) .& (scalars .<= 255)
            if clustered { eligible = eligible .& (scalars .!= 0xa9) .& (scalars .!= 0xae) }
            if !all(eligible) { break }
        }
        if decGraphics {
            for lane in 0..<4 { scalars[lane] = ScreenCharset.Mapping.special.translate(scalars[lane]) }
        }
        let words = pen | (SIMD4<UInt64>(truncatingIfNeeded: scalars) &<< shift)
        destination.storeBytes(of: words, as: SIMD4<UInt64>.self)
        index += 4
    }
    while index < limit, cells[index] & CellWord.pattern == pattern {
        let cp = decGraphics ? ScreenCharset.Mapping.special.translate(source[index]) : source[index]
        if let clustered, cp < 16 || cp > 255 || clustered && (cp == 0xa9 || cp == 0xae) { break }
        cells[index] = template | UInt64(cp) << CellWord.contentShift
        index += 1
    }
    return index
}

private nonisolated func storeWide(
    _ cells: UnsafeMutablePointer<UInt64>, _ source: UnsafePointer<UInt32>, _ count: Int,
    _ template: UInt64, _ spacer: UInt64
) {
    for index in 0..<count {
        cells[index * 2] = template | UInt64(source[index]) << CellWord.contentShift
        cells[index * 2 + 1] = spacer
    }
}

// Fill one row segment, stopping before a grapheme, a hyperlink or an existing
// wide character that needs the scalar terminal's cleanup. A nonzero spacer
// identifies a wide run. The return value is the number of cells written.
// swiftlint:disable:next function_parameter_count
nonisolated func fillScreenCells(
    _ cells: UnsafeMutablePointer<UInt64>, _ source: UnsafePointer<UInt32>, _ cellCount: Int,
    _ template: UInt64, _ spacer: UInt64, _ charset: ScreenCharset.Mapping,
    _ styleItems: UnsafeMutableRawPointer, _ styleLedger: UnsafeMutableRawPointer
) -> Int {
    let styles = PageStyleReferences(items: styleItems, ledger: styleLedger.assumingMemoryBound(to: PageReferenceLedger.self))
    let newStyle = CellWord.style(template)
    var index = 0
    while index < cellCount {
        let first = cells[index] & CellWord.pattern
        if CellWord.requiresCleanup(first) { break }
        let oldStyle = CellWord.style(first)
        if spacer == 0 {
            let count = writeMatchingNarrow(cells + index, source + index, cellCount - index, template, first, charset)
            if oldStyle != newStyle { styles.transfer(from: oldStyle, to: newStyle, count: UInt16(count)) }
            index += count
            continue
        }

        let end = matchingCells(cells, from: index, limit: cellCount, pattern: first)
        let count = (end - index) & ~1
        if count == 0 {
            // A pair straddles two old styles or content tags. Inspect both
            // halves before changing either one's style references or bits.
            let second = cells[index + 1]
            if CellWord.requiresCleanup(second) { break }
            let secondStyle = CellWord.style(second)
            if oldStyle != newStyle { styles.transfer(from: oldStyle, to: newStyle, count: 1) }
            if secondStyle != newStyle { styles.transfer(from: secondStyle, to: newStyle, count: 1) }
            storeWide(cells + index, source + index / 2, 1, template, spacer)
            index += 2
            continue
        }

        if oldStyle != newStyle { styles.transfer(from: oldStyle, to: newStyle, count: UInt16(count)) }
        storeWide(cells + index, source + index / 2, count / 2, template, spacer)
        index += count
    }
    return index
}
