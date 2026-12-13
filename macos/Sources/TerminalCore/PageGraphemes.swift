// Both the keys and the payload locations are page-relative. A page copied
// for scrollback, resize, or rendering can be queried at its new address.
nonisolated struct PageGraphemes {
    struct Suffix: BitwiseCopyable {
        var count: Int
        var offset: UInt32
    }

    let base: UnsafeMutableRawPointer
    let map: PageCellMap<Suffix>

    init(base: UnsafeMutableRawPointer, layout: PageCellMapLayout) {
        self.base = base
        map = .init(base: base, layout: layout)
    }

    func lookup(_ key: UInt32) -> Suffix? { map.lookup(key) }

    func clear(_ key: UInt32, arena: GraphemeArenaLayout) {
        release(map.take(key)!, in: arena)
        let cell = (base + Int(key)).assumingMemoryBound(to: UInt64.self)
        cell.pointee &= ~CellWord.contentTag
    }

    enum Result: UInt8 { case success, arenaFull, mapFull }

    func set(_ key: UInt32, row: UnsafeMutablePointer<UInt64>, codepoints: UnsafeBufferPointer<UInt32>, arena: GraphemeArenaLayout) -> Result {
        let count = min(codepoints.count, 64)
        guard let suffix = allocate(count, in: arena) else { return .arenaFull }
        guard map.size.pointee < map.capacity else {
            release(suffix, in: arena)
            return .mapFull
        }
        (base + Int(suffix.offset)).copyMemory(from: codepoints.baseAddress!, byteCount: count * 4)
        map.insert(key, suffix)
        let cell = (base + Int(key)).assumingMemoryBound(to: UInt64.self)
        cell.pointee = (cell.pointee & ~CellWord.contentTag) | 1
        row.pointee |= 1 << 34
        return .success
    }

    func append(_ key: UInt32, row: UnsafeMutablePointer<UInt64>, codepoint: UInt32, arena: GraphemeArenaLayout) -> Result {
        let cell = (base + Int(key)).assumingMemoryBound(to: UInt64.self)
        if cell.pointee & CellWord.contentTag != 1 {
            return withUnsafePointer(to: codepoint) { set(key, row: row, codepoints: .init(start: $0, count: 1), arena: arena) }
        }
        let entry = map.entry(key)!
        var old = entry.pointee
        guard old.count < 64 else { return .success }
        if !old.count.isMultiple(of: 4) {
            (base + Int(old.offset)).storeBytes(of: codepoint, toByteOffset: old.count * 4, as: UInt32.self)
            old.count += 1
            entry.pointee = old
        } else {
            guard let next = allocate(old.count + 1, in: arena) else { return .arenaFull }
            let destination = base + Int(next.offset)
            destination.copyMemory(from: base + Int(old.offset), byteCount: old.count * 4)
            destination.storeBytes(of: codepoint, toByteOffset: old.count * 4, as: UInt32.self)
            entry.pointee = next
            release(old, in: arena)
        }
        return .success
    }

    private func allocate(_ count: Int, in arena: GraphemeArenaLayout) -> Suffix? {
        let words = (base + Int(arena.bitmap)).assumingMemoryBound(to: UInt64.self)
        guard let chunk = PageChunkBitmap.allocate(
            .init(start: words, count: arena.word_count), count: (count + 3) / 4, hint: &arena.search_start!.pointee
        ) else { return nil }
        return Suffix(count: count, offset: arena.chunks + UInt32(chunk * 16))
    }

    private func release(_ suffix: Suffix, in arena: GraphemeArenaLayout) {
        let words = (base + Int(arena.bitmap)).assumingMemoryBound(to: UInt64.self)
        let start = Int(suffix.offset - arena.chunks) / 16
        PageChunkBitmap.release(words, start: start, count: (suffix.count + 3) / 4, hint: &arena.search_start!.pointee)
    }
}
