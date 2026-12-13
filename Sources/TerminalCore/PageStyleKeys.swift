// The page stores three tagged colors and the style flags in a 28-byte
// record. Inactive union bytes and padding may be uninitialized.
nonisolated struct PageStyleKeys: PageReferenceValues {
    let stride = 36
    let metadataOffset = 28
    let valueOffset = 0
    let valueBytes = 28

    static let flagsOffset = 24

    enum Color: Int { case foreground = 0, background = 8, underline = 16 }
    enum ColorKind: UInt8 { case none, palette, rgb }

    enum Flag {
        static let bold: UInt16 = 1 << 0
        static let italic: UInt16 = 1 << 1
        static let faint: UInt16 = 1 << 2
        static let blink: UInt16 = 1 << 3
        static let inverse: UInt16 = 1 << 4
        static let invisible: UInt16 = 1 << 5
        static let strikethrough: UInt16 = 1 << 6
        static let overline: UInt16 = 1 << 7
        static let underline: UInt16 = 7 << 8
    }

    func flags(_ key: UnsafeRawPointer) -> UInt16 {
        key.load(fromByteOffset: Self.flagsOffset, as: UInt16.self)
    }

    private func payloadMask(_ tag: UInt64) -> UInt64 {
        tag == 2 ? 0xffffff : (tag == 1 ? 0xff : 0)
    }

    func color(_ key: UnsafeRawPointer, at field: Color) -> UInt64 {
        let raw = key.loadUnaligned(fromByteOffset: field.rawValue, as: UInt64.self)
        let tag = (raw >> 32) & 255
        return (raw & payloadMask(tag)) << 8 | tag
    }

    private func equalColor(_ key: UnsafeRawPointer, _ resident: UnsafeRawPointer, at offset: Int) -> Bool {
        let lhs = key.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
        let rhs = resident.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
        let mask = (UInt64(255) << 32) | payloadMask((lhs >> 32) & 255)
        return (lhs ^ rhs) & mask == 0
    }

    func equals(_ key: UnsafeRawPointer, _ resident: UnsafeRawPointer) -> Bool {
        flags(key) == flags(resident)
            && equalColor(key, resident, at: 0)
            && equalColor(key, resident, at: 8)
            && equalColor(key, resident, at: 16)
    }

    func isDefault(_ key: UnsafeRawPointer) -> Bool {
        flags(key) == 0
            && key.load(fromByteOffset: 4, as: UInt8.self) == 0
            && key.load(fromByteOffset: 12, as: UInt8.self) == 0
            && key.load(fromByteOffset: 20, as: UInt8.self) == 0
    }

    func hash(_ key: UnsafeRawPointer) -> UInt64 {
        // The original 128-bit style key places three tag bytes first, then
        // three 24-bit colors and the flags. Preserve its folded hash so page
        // clones, ID reuse and out-of-space decisions stay identical.
        let fg = color(key, at: .foreground)
        let bg = color(key, at: .background)
        let underline = color(key, at: .underline)
        let flags = UInt64(self.flags(key))
        let low = (fg & 255) | (bg & 255) << 8 | (underline & 255) << 16 | (fg >> 8) << 24 | (bg >> 8) << 48
        let high = (bg >> 24) | (underline >> 8) << 8 | flags << 32
        var word = low ^ high
        let multiplier: UInt64 = 0xbea225f9eb34556d
        word = (word ^ (word >> 32)) &* multiplier
        word = (word ^ (word >> 29)) &* multiplier
        word = (word ^ (word >> 32)) &* multiplier
        return word ^ (word >> 29)
    }

    func discard(_ key: UnsafeRawPointer) {}
}

// A cell run borrows its page's counters directly while it is being changed.
nonisolated struct PageStyleReferences {
    let items: UnsafeMutableRawPointer
    let ledger: UnsafeMutablePointer<PageReferenceLedger>

    private func references(_ id: UInt16) -> UnsafeMutablePointer<UInt16> {
        let keys = PageStyleKeys()
        let offset = Int(id) * keys.stride + keys.metadataOffset + 4
        return (items + offset).assumingMemoryBound(to: UInt16.self)
    }

    func transfer(from old: UInt16, to new: UInt16, count: UInt16) {
        if old != 0 { PageReferenceCounts.release(ledger, references(old), count) }
        if new != 0 { PageReferenceCounts.use(references(new), count) }
    }

    func releaseRun(_ id: UInt16, count: UInt16) {
        PageReferenceCounts.release(ledger, references(id), count)
    }
}
