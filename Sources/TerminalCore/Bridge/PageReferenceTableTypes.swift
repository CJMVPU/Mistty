// Values with page-relative payloads compare and release them in their owning
// arena. Their bucket and reference management are shared with styles.
private nonisolated struct PageValueCallbacks: PageReferenceValues {
    let view: RefView
    var stride: Int { Int(view.stride) }
    var metadataOffset: Int { Int(view.metadata_offset) }
    var valueOffset: Int { Int(view.value_offset) }
    var valueBytes: Int { Int(view.value_bytes) }
    func hash(_ key: UnsafeRawPointer) -> UInt64 { view.hash(view.context, key) }
    func equals(_ key: UnsafeRawPointer, _ resident: UnsafeRawPointer) -> Bool {
        view.equals(view.context, key, resident)
    }
    func discard(_ key: UnsafeRawPointer) { view.deleted?(view.context, key) }
}

private nonisolated func referenceTable(
    _ view: RefView, _ ledger: UnsafeMutablePointer<PageReferenceLedger>
) -> PageReferenceTable<PageValueCallbacks> {
    PageReferenceTable(storage: .init(table: view.table, items: view.items), bounds: .init(capacity: view.capacity, mask: view.mask),
                       values: PageValueCallbacks(view: view), ledger: ledger)
}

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
