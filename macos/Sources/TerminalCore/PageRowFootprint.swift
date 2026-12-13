// Count references in the selected rows only. An OSC 8 string is stored
// once per unique link, although every linked cell consumes a map slot.
private nonisolated struct PageIDSet {
    private var words = InlineArray<1024, UInt64>(repeating: 0)

    mutating func insert(_ id: UInt16) -> Bool {
        let index = Int(id >> 6)
        let bit = UInt64(1) << (id & 63)
        if words[index] & bit != 0 { return false }
        words[index] |= bit
        return true
    }
}

nonisolated struct PageRowFootprint {
    let source: UnsafeRawPointer
    let graphemes: PageGraphemes
    let links: PageCellMap<UInt16>
    let linkItems: UnsafeRawPointer

    func capacity(rows: UnsafeBufferPointer<UInt64>, columns: UInt16) -> HistoryCapacity {
        var styles = 0, distinctLinks = 0, linkedCells = 0
        var graphemeBytes = 0, stringBytes = 0
        var styleIDs = PageIDSet()
        var linkIDs = PageIDSet()
        for row in rows {
            let offset = Int(UInt32(truncatingIfNeeded: row))
            let cells = (source + offset).assumingMemoryBound(to: UInt64.self)
            for column in 0..<Int(columns) {
                let word = cells[column]
                let style = CellWord.style(word)
                if style != 0, styleIDs.insert(style) { styles += 1 }
                let key = UInt32(offset + column * 8)
                if word & CellWord.contentTag == 1, let suffix = graphemes.lookup(key) {
                    graphemeBytes += (suffix.count + 3) / 4 * 16
                }
                if word & CellWord.hyperlink != 0 {
                    linkedCells += 1
                    if let id = links.lookup(key), linkIDs.insert(id) {
                        distinctLinks += 1
                        stringBytes += PageHyperlinkInterner.stringBytes(sourceItems: linkItems, id: id)
                    }
                }
            }
        }
        let linkEntries = max(PageStoreLayout.referenceCapacity(for: distinctLinks), (linkedCells + 15) / 16)
        return HistoryCapacity(cols: columns, rows: UInt16(rows.count),
                               styles: UInt16(clamping: PageStoreLayout.referenceCapacity(for: styles)),
                               hyperlink_bytes: UInt16(clamping: linkEntries * MemoryLayout<PhysicalHyperlinkItem>.stride),
                               grapheme_bytes: UInt32(graphemeBytes), string_bytes: UInt32(stringBytes))
    }
}
