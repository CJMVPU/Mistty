import Darwin

/// A row can outlive the page, its style interner and the scrollback chain.
/// Only changed rows allocate, and plain text needs only the word buffer.
nonisolated final class TerminalViewportRow {
    let position: ScreenIdentity.Position
    let text: RenderTextRow
    let styles: UnsafeMutableRawPointer?
    let prompt: Bool

    init(pin: PagePosition, page: UnsafeMutablePointer<PhysicalPageHeader>, header: UInt64, columns: Int) {
        position = .init(pin)
        prompt = header >> 37 & 3 != 0
        let base = page.pointee.memory.memory!
        let offset = UInt32(truncatingIfNeeded: header)
        let words = UnsafeMutablePointer<UInt64>.allocate(capacity: columns)
        words.initialize(from: (base + Int(offset)).assumingMemoryBound(to: UInt64.self), count: columns)
        let keys = PageStyleKeys()
        if header & EraseRowFlag.styled != 0 {
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: columns * keys.valueBytes, alignment: 4)
            let items = base + Int(page.pointee.styles.items)
            for x in 0..<columns {
                let id = CellWord.style(words[x])
                if id != 0 {
                    (buffer + x * keys.valueBytes).copyMemory(from: items + Int(id) * keys.stride, byteCount: keys.valueBytes)
                }
            }
            styles = buffer
        } else {
            styles = nil
        }
        var tails: UnsafeMutablePointer<RenderRowMarks>?
        if header & EraseRowFlag.grapheme != 0 {
            let map = PageGraphemes(base: base, layout: page.pointee.grapheme_map)
            let marks = UnsafeMutablePointer<RenderRowMarks>.allocate(capacity: columns)
            marks.initialize(repeating: .init(), count: columns)
            for x in 0..<columns where words[x] & CellWord.contentTag == 1 {
                guard let suffix = map.lookup(offset + UInt32(x * 8)) else { continue }
                let owned = UnsafeMutablePointer<UInt32>.allocate(capacity: suffix.count)
                owned.initialize(from: (base + Int(suffix.offset)).assumingMemoryBound(to: UInt32.self), count: suffix.count)
                marks[x] = .init(scalars: UnsafePointer(owned), count: suffix.count)
            }
            tails = marks
        }
        text = .init(cells: UnsafePointer(words), tails: UnsafePointer(tails), columns: columns, wraps: header & (1 << 32) != 0)
    }

    /// A screen edit can invalidate accessibility text without changing most
    /// rows. Verify otherwise clean rows against the owned snapshot before
    /// reusing them. Page-local style IDs and grapheme keys can be recycled.
    func matches(page: UnsafeMutablePointer<PhysicalPageHeader>, header: UInt64) -> Bool {
        guard prompt == (header >> 37 & 3 != 0), text.wraps == (header & (1 << 32) != 0),
              (styles != nil) == (header & EraseRowFlag.styled != 0),
              (text.tails != nil) == (header & EraseRowFlag.grapheme != 0) else { return false }
        let base = page.pointee.memory.memory!
        let offset = UInt32(truncatingIfNeeded: header)
        guard memcmp(text.cells, base + Int(offset), text.columns * MemoryLayout<UInt64>.stride) == 0 else { return false }
        if let styles {
            let keys = PageStyleKeys()
            let items = base + Int(page.pointee.styles.items)
            for x in 0..<text.columns {
                let id = CellWord.style(text.cells[x])
                if id != 0 && memcmp(styles + x * keys.valueBytes, items + Int(id) * keys.stride, keys.valueBytes) != 0 {
                    return false
                }
            }
        }
        if let tails = text.tails {
            let map = PageGraphemes(base: base, layout: page.pointee.grapheme_map)
            for x in 0..<text.columns where text.cells[x] & CellWord.contentTag == 1 {
                guard let suffix = map.lookup(offset + UInt32(x * 8)), let scalars = tails[x].scalars,
                      tails[x].count == suffix.count,
                      memcmp(scalars, base + Int(suffix.offset), suffix.count * MemoryLayout<UInt32>.stride) == 0 else { return false }
            }
        }
        return true
    }

    deinit {
        text.cells.deallocate()
        styles?.deallocate()
        if let tails = text.tails {
            for x in 0..<text.columns { tails[x].scalars?.deallocate() }
            tails.deallocate()
        }
    }
}
