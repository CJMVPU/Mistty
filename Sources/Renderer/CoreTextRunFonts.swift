import Darwin

nonisolated extension FontMatch {
    fileprivate var key: UInt64 {
        // The low bits mix the style and variation selector into the scalar
        // bucket, while the high bits keep all three values distinguishable.
        let tag = UInt64(style) | (presentation == 0 ? 0 : (presentation == 1 ? 8 : 24))
        return UInt64(scalar) ^ tag | tag << 32
    }
}

/// One table per shared grid. A slot caches either a missing face or a full
/// 16-bit collection index, including built-in sprite and styled faces.
nonisolated extension FontMatchTable {
    /// Row shaping already looked up the key under a shared lock. Always
    /// check again after acquiring exclusive access, including negative hits.
    static func resolve(_ table: UnsafeMutablePointer<Self>, lock: UnsafeMutablePointer<pthread_rwlock_t>,
                        request: FontMatch, missed: Bool, load: () -> Int32) -> Int32 {
        if !missed {
            precondition(pthread_rwlock_rdlock(lock) == 0)
            let hit = table.pointee.lookup(request)
            precondition(pthread_rwlock_unlock(lock) == 0)
            if hit != -2 { return hit }
        }
        precondition(pthread_rwlock_wrlock(lock) == 0)
        defer { precondition(pthread_rwlock_unlock(lock) == 0) }
        let hit = table.pointee.lookup(request)
        if hit != -2 { return hit }
        guard table.pointee.reserveMatch() else { return -2 }
        let index = load()
        if index >= -1 { table.pointee.publish(request, index: index) }
        return index
    }

    private func bucket(_ key: UInt64) -> Int {
        // Consecutive CJK scalars in several styles share many low bits. Use
        // the high bits of the product to include the style and presentation.
        let mixed = key &* 0x9e37_79b9_7f4a_7c15
        return Int(mixed >> (64 - capacity.trailingZeroBitCount))
    }

    func lookup(_ request: FontMatch) -> Int32 {
        guard let slots else { return -2 }
        let key = request.key, mask = capacity - 1
        var i = bucket(key)
        while slots[i] != 0 {
            let word = slots[i]
            if word >> 17 == key { return Int32(word & 0x1ffff) - 2 }
            i = (i + 1) & mask
        }
        return -2
    }

    mutating func reserveMatch(allocate: (Int, Int) -> UnsafeMutableRawPointer? = { calloc($0, $1) }) -> Bool {
        if used < capacity - capacity / 4 { return true }
        guard capacity <= Int.max / 2 else { return false }
        let size = capacity == 0 ? 256 : capacity * 2
        guard let allocation = allocate(size, MemoryLayout<UInt64>.stride) else { return false }
        let previous = self
        slots = allocation.bindMemory(to: UInt64.self, capacity: size)
        capacity = size
        if let old = previous.slots {
            for word in UnsafeBufferPointer(start: old, count: previous.capacity) where word != 0 { insert(word) }
            free(old)
        }
        return true
    }

    mutating func publish(_ request: FontMatch, index: Int32) {
        insert(request.key << 17 | UInt64(index + 2))
        used += 1
    }

    private func insert(_ word: UInt64) {
        let mask = capacity - 1
        var i = bucket(word >> 17)
        while slots[i] != 0 { i = (i + 1) & mask }
        slots[i] = word
    }
}

nonisolated protocol RowFontSource {
    func matchFace(_ request: FontMatch) -> Int32
    func coversGlyph(_ index: UInt16, _ scalar: UInt32, _ mode: UInt8) -> Bool
}

nonisolated extension RunFonts: RowFontSource {
    func matchFace(_ request: FontMatch) -> Int32 {
        let found = cache.pointee.lookup(request)
        return found == -2 ? load!(context, request) : found
    }

    func coversGlyph(_ index: UInt16, _ scalar: UInt32, _ mode: UInt8) -> Bool {
        supports!(context, index, scalar, mode)
    }
}

nonisolated extension RunFonts {
    struct Resolved {
        let face: UInt16
        var replacement: UInt32 = 0
    }

}

nonisolated extension RowFontSource {
    /// Only the first variation selector constrains the base glyph. Joiners and
    /// selectors do not need glyph coverage of their own in the chosen face.
    func resolve(_ column: RunColumn, style: UInt8) -> RunFonts.Resolved? {
        let marks = UnsafeBufferPointer(start: column.marks, count: column.mark_count)
        let first = (marks.first ?? 0) & 0x1f_ffff
        let mode: UInt8 = first == 0xfe0e ? 1 : (first == 0xfe0f ? 2 : 0)
        func match(_ scalar: UInt32, _ presentation: UInt8) -> Int32 {
            let request = FontMatch(scalar: scalar, style: style, presentation: presentation)
            return matchFace(request)
        }
        func needsGlyph(_ scalar: UInt32) -> Bool {
            scalar != 0xfe0e && scalar != 0xfe0f && scalar != 0x200d
        }
        let blank = column.scalar == 0 || column.scalar == 0x10eeee
        let scalar: UInt32 = blank ? 32 : column.scalar
        let primary = match(scalar, mode)
        if primary == -2 { return nil }
        if primary >= 0 {
            if blank || !column.grapheme { return .init(face: UInt16(primary)) }
            func covers(_ index: UInt16) -> Bool {
                guard coversGlyph(index, scalar, mode) else { return false }
                for raw in marks {
                    let mark = raw & 0x1f_ffff
                    if needsGlyph(mark) && !coversGlyph(index, mark, 0) { return false }
                }
                return true
            }
            if covers(UInt16(primary)) { return .init(face: UInt16(primary)) }
            for raw in marks {
                let mark = raw & 0x1f_ffff
                guard needsGlyph(mark) else { continue }
                let candidate = match(mark, 0)
                if candidate == -2 { return nil }
                if candidate < 0 { break }
                if covers(UInt16(candidate)) { return .init(face: UInt16(candidate)) }
            }
        }
        let replacement = match(0xfffd, mode)
        if replacement == -2 { return nil }
        if replacement >= 0 { return .init(face: UInt16(replacement), replacement: 0xfffd) }
        let space = match(32, mode)
        return space < 0 ? nil : .init(face: UInt16(space), replacement: 32)
    }
}
