import Darwin

// ID 0 is reserved. A successful retain returns a live destination ID.
// Resident strings belong to the destination bitmap even when the lookup key
// borrows its strings from another page.
nonisolated struct PageHyperlinkInterner {
    let base: UnsafeMutableRawPointer
    let store: PageHyperlinkInternerStorage

    static func stringBytes(sourceItems: UnsafeRawPointer, id: UInt16) -> Int {
        let entry = (sourceItems + Int(id) * MemoryLayout<PhysicalHyperlinkItem>.stride).load(as: PhysicalHyperlinkEntry.self)
        return ((entry.uri_length + 31) & ~31) + (entry.id_tag == 0 ? (Int(entry.id_payload) + 31) & ~31 : 0)
    }

    private var bitmap: UnsafeMutableBufferPointer<UInt64> {
        .init(start: (base + Int(store.strings.bitmap)).assumingMemoryBound(to: UInt64.self), count: store.strings.word_count)
    }

    fileprivate func free(_ offset: UInt32, length: Int) {
        guard length != 0 else { return }
        PageChunkBitmap.release(bitmap.baseAddress!, start: Int(offset - store.strings.chunks) / 32,
                                count: (length + 31) / 32, hint: &store.strings.search_start!.pointee)
    }

    private func copy(_ bytes: UnsafeRawPointer, count: Int) -> UInt32? {
        guard count != 0 else { return 0 }
        guard let chunk = PageChunkBitmap.allocate(bitmap, count: (count + 31) / 32, hint: &store.strings.search_start!.pointee) else { return nil }
        let offset = store.strings.chunks + UInt32(chunk * 32)
        (base + Int(offset)).copyMemory(from: bytes, byteCount: count)
        return offset
    }

    private func table(keyBase: UnsafeRawPointer) -> PageReferenceTable<HyperlinkKeys> {
        .init(storage: store.values, bounds: store.bounds, values: .init(owner: self, keyBase: keyBase), ledger: store.ledger)
    }

    func find(_ key: UnsafeRawPointer, source: UnsafeRawPointer) -> UInt16 {
        let borrowed = table(keyBase: source)
        return borrowed.find(key, hash: borrowed.values.hash(key))
    }

    func addOwned(_ key: UnsafeRawPointer, preferred: UInt16) -> Int32 {
        table(keyBase: UnsafeRawPointer(base)).add(key, preferred: preferred)
    }

    static func equal(_ key: UnsafeRawPointer, at keyBase: UnsafeRawPointer, to resident: UnsafeRawPointer, at base: UnsafeRawPointer) -> Bool {
        let left = PageHyperlinkInput(entry: key.load(as: PhysicalHyperlinkEntry.self), base: keyBase)
        return left.matches(PageHyperlinkInput(entry: resident.load(as: PhysicalHyperlinkEntry.self), base: base))
    }

    // A replacement page may already contain the cursor's link, including its
    // only copy of a long URI. Lookup must work even when the arena is full.
    func retainExisting(_ key: PageHyperlinkInput) -> UInt16? {
        let owned = table(keyBase: UnsafeRawPointer(base))
        let id = owned.find(hash: PageHyperlinkHash.value(key)) { resident in
            key.matches(PageHyperlinkInput(entry: resident.load(as: PhysicalHyperlinkEntry.self), base: UnsafeRawPointer(base)))
        }
        guard id != 0 else { return nil }
        owned.retain(id, count: 1)
        return id
    }

    func retain(sourceBase: UnsafeMutableRawPointer, sourceItems: UnsafeRawPointer, id: UInt16) -> Int32 {
        let owned = table(keyBase: UnsafeRawPointer(base))
        if base == sourceBase {
            owned.retain(id, count: 1)
            return Int32(id)
        }
        let key = sourceItems + Int(id) * MemoryLayout<PhysicalHyperlinkItem>.stride
        if store.bounds.capacity > 0 {
            let existing = find(key, source: UnsafeRawPointer(sourceBase))
            if existing != 0 {
                owned.retain(existing, count: 1)
                return Int32(existing)
            }
        }
        let entry = key.load(as: PhysicalHyperlinkEntry.self)
        return acquire(uri: sourceBase + Int(entry.uri_offset), length: entry.uri_length,
                       explicit: entry.id_tag == 0 ? sourceBase + Int(entry.id_offset) : nil,
                       payload: entry.id_payload, preferred: id)
    }

    func acquire(uri: UnsafeRawPointer, length: Int, explicit: UnsafeRawPointer?, payload: UInt64, preferred: UInt16) -> Int32 {
        guard let offset = copy(uri, count: length) else { return -1 }
        var entry = PhysicalHyperlinkEntry()
        entry.uri_offset = offset
        entry.uri_length = length
        entry.id_payload = payload
        if let explicit {
            guard let identifier = copy(explicit, count: Int(payload)) else {
                free(offset, length: length)
                return -1
            }
            entry.id_offset = identifier
        } else {
            entry.id_tag = 1
        }
        let owned = table(keyBase: UnsafeRawPointer(base))
        return withUnsafePointer(to: &entry) { next in
            let chosen = owned.add(next, preferred: preferred)
            if chosen >= 0 { return chosen == 0 ? Int32(preferred) : chosen }
            owned.values.discard(next)
            return chosen == -1 ? -2 : -3
        }
    }
}

private nonisolated struct HyperlinkKeys: PageReferenceValues {
    let owner: PageHyperlinkInterner
    let keyBase: UnsafeRawPointer
    let stride = MemoryLayout<PhysicalHyperlinkItem>.stride
    let metadataOffset = MemoryLayout<PhysicalHyperlinkEntry>.stride
    let valueOffset = 0
    let valueBytes = MemoryLayout<PhysicalHyperlinkEntry>.size

    func hash(_ key: UnsafeRawPointer) -> UInt64 { PageHyperlinkHash.value(key.load(as: PhysicalHyperlinkEntry.self), base: keyBase) }

    func equals(_ key: UnsafeRawPointer, _ resident: UnsafeRawPointer) -> Bool {
        PageHyperlinkInterner.equal(key, at: keyBase, to: resident, at: UnsafeRawPointer(owner.base))
    }

    func discard(_ key: UnsafeRawPointer) {
        let entry = key.load(as: PhysicalHyperlinkEntry.self)
        if entry.id_tag == 0 { owner.free(entry.id_offset, length: Int(entry.id_payload)) }
        owner.free(entry.uri_offset, length: entry.uri_length)
    }
}

nonisolated extension PageHyperlinkInput {
    init(entry: PhysicalHyperlinkEntry, base: UnsafeRawPointer) {
        let explicit = entry.id_tag == 0
        self.init(uri: (base + Int(entry.uri_offset)).assumingMemoryBound(to: UInt8.self), uri_length: entry.uri_length,
                  explicit_id: explicit ? (base + Int(entry.id_offset)).assumingMemoryBound(to: UInt8.self) : nil,
                  id_length: explicit ? Int(entry.id_payload) : 0, implicit_id: UInt32(truncatingIfNeeded: entry.id_payload))
    }

    func matches(_ other: Self) -> Bool {
        guard uri_length == other.uri_length else { return false }
        if let id = explicit_id {
            guard let otherID = other.explicit_id, id_length == other.id_length, memcmp(id, otherID, id_length) == 0 else { return false }
        } else if other.explicit_id != nil || implicit_id != other.implicit_id { return false }
        return memcmp(uri, other.uri, uri_length) == 0
    }
}
