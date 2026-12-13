// Each OSC 8 cell holds one reference to an interned hyperlink. The caller
// transfers an already-retained ID on set, including replacement by the same ID.
nonisolated struct PageHyperlinks {
    let base: UnsafeMutableRawPointer
    let store: PageHyperlinkStorage
    let map: PageCellMap<UInt16>

    init(base: UnsafeMutableRawPointer, store: PageHyperlinkStorage) {
        self.base = base
        self.store = store
        map = .init(base: base, layout: store.map)
    }

    private func references(_ id: UInt16) -> UnsafeMutablePointer<UInt16> {
        let address = UnsafeMutableRawPointer(store.first_reference!) + Int(id) * Int(store.stride)
        return address.assumingMemoryBound(to: UInt16.self)
    }

    func retain(_ id: UInt16) { PageReferenceCounts.use(references(id), 1) }

    func release(_ id: UInt16) { PageReferenceCounts.release(store.ledger!, references(id), 1) }

    func attachNew(_ key: UInt32, row: UnsafeMutablePointer<UInt64>, id: UInt16) {
        map.insert(key, id)
        (base + Int(key)).assumingMemoryBound(to: UInt64.self).pointee |= CellWord.hyperlink
        row.pointee |= EraseRowFlag.hyperlink
    }

    func set(_ key: UInt32, row: UnsafeMutablePointer<UInt64>, id: UInt16) -> Bool {
        let result = map.update(key, id, limit: map.capacity * 80 / 100)
        guard result.stored else { return false }
        if let previous = result.previous { release(previous) }
        (base + Int(key)).assumingMemoryBound(to: UInt64.self).pointee |= CellWord.hyperlink
        row.pointee |= EraseRowFlag.hyperlink
        return true
    }

    func clear(_ key: UInt32) {
        guard let id = map.take(key) else { return }
        release(id)
        (base + Int(key)).assumingMemoryBound(to: UInt64.self).pointee &= ~CellWord.hyperlink
    }
}
