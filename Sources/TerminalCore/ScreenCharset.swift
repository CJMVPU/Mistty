// Four two-bit graphic-set registers occupy the low byte. GL, GR and the
// single-shift slot follow. Only an actual cell write consumes a single shift.
nonisolated enum ScreenCharset {
    static let initial: UInt16 = 2 << 10 // GR selects G2.
    enum Change: UInt8 { case designate, lockGL, lockGR, single }
    private static let pending: UInt16 = 1 << 14
    private static let translate: UInt16 = 1 << 15

    enum Mapping: UInt16 {
        case utf8, ascii, british, special

        // DEC graphics occupy 0x60...0x7e. The final entry preserves DEL so the
        // entire 0x60...0x7f block can be indexed with its low five bits.
        private static let graphics: InlineArray<32, UInt16> = [
            0x25c6, 0x2592, 0x2409, 0x240c, 0x240d, 0x240a, 0x00b0, 0x00b1, 0x2424, 0x240b,
            0x2518, 0x2510, 0x250c, 0x2514, 0x253c, 0x23ba, 0x23bb, 0x2500, 0x23bc, 0x23bd,
            0x251c, 0x2524, 0x2534, 0x252c, 0x2502, 0x2264, 0x2265, 0x03c0, 0x2260, 0x00a3, 0x00b7, 0x007f
        ]

        @inline(__always)
        func translate(_ scalar: UInt32) -> UInt32 {
            switch self {
            case .utf8, .ascii: return scalar
            case .british: return scalar > 255 ? 32 : scalar == 0x23 ? 0xa3 : scalar
            case .special:
                let graphic = UInt32(Self.graphics[Int(scalar & 31)])
                return scalar >> 5 == 3 ? graphic : scalar <= 255 ? scalar : 32
            }
        }
    }

    @inline(__always)
    static func singleShiftPending(_ register: UInt16) -> Bool { register & pending != 0 }

    @inline(__always)
    static func needsMapping(_ register: UInt16) -> Bool { register & translate != 0 }

    @inline(__always)
    static func active(_ register: UInt16) -> Mapping {
        let slot = (register >> (register & pending == 0 ? 8 : 12)) & 3
        return Mapping(rawValue: (register >> (slot * 2)) & 3)!
    }

    private static func updateFastPath(_ register: UInt16) -> UInt16 {
        register & pending != 0 || active(register).rawValue >= Mapping.british.rawValue ? register | translate : register & ~translate
    }

    static func change(_ register: UInt16, _ change: Change, slot: UInt16, set: UInt16) -> UInt16 {
        let shift: UInt16
        let value: UInt16
        switch change {
        case .designate:
            shift = slot * 2
            value = set
        case .lockGL, .lockGR, .single:
            shift = change == .lockGL ? 8 : change == .lockGR ? 10 : 12
            value = slot
        }
        let updated = (register & ~(3 << shift)) | value << shift
        return updateFastPath(change == .single ? updated | pending : updated)
    }

    @inline(__always)
    static func consume(_ word: UInt64, register: UnsafeMutablePointer<UInt16>) -> UInt64 {
        let state = register.pointee
        guard needsMapping(state) else { return word }
        let mapping = active(state)
        if state & pending != 0 { register.pointee = updateFastPath(state & ~(pending | (3 << 12))) }
        let mask = UInt64(0x1f_ffff) << CellWord.contentShift
        let scalar = UInt32((word & mask) >> CellWord.contentShift)
        return (word & ~mask) | UInt64(mapping.translate(scalar)) << CellWord.contentShift
    }
}
