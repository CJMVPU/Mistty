public nonisolated func addPageStyle(
    _ storage: PageReferenceStorage, _ ledger: UnsafeMutablePointer<PageReferenceLedger>,
    _ bounds: PageReferenceBounds, _ key: UnsafeRawPointer, _ preferred: UInt16
) -> Int32 {
    PageReferenceTable(storage: storage, bounds: bounds, values: PageStyleKeys(), ledger: ledger).add(key, preferred: preferred)
}

public nonisolated func replacePageStyle(
    _ storage: PageReferenceStorage, _ ledger: UnsafeMutablePointer<PageReferenceLedger>,
    _ bounds: PageReferenceBounds, _ key: UnsafeMutableRawPointer, _ change: StyleChange
) -> Int32 {
    let keys = PageStyleKeys()
    let table = PageReferenceTable(storage: storage, bounds: bounds, values: keys, ledger: ledger)
    if let undo = change.undo, !CursorRendition(style: key, undo: undo).apply(change.rendition) { return Int32(change.previous) }
    if change.previous != 0 { table.release(change.previous, count: 1) }
    return keys.isDefault(key) ? 0 : table.add(key, preferred: 0)
}
