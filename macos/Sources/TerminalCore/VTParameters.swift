// The parser retains this word and its 24 parameter slots across PTY reads.
// Bits 0–23 record colons, 24–31 the slot count and 32–47 the partial value.
// Bits 48 and 49 mark a pending digit and overflow. The high byte returns the
// number of already decoded SGR operations when the final byte was 'm'.
nonisolated struct VTParameters {
    var colons: UInt32
    var count: Int
    var value: UInt32
    var hasDigit: Bool

    init(word: UInt64) {
        colons = UInt32(truncatingIfNeeded: word) & 0xff_ffff
        count = Int(UInt8(truncatingIfNeeded: word >> 24))
        value = UInt32(UInt16(truncatingIfNeeded: word >> 32))
        hasDigit = word & (1 << 48) != 0
    }

    var word: UInt64 {
        UInt64(colons) | UInt64(count) << 24 | UInt64(value) << 32 | (hasDigit ? 1 << 48 : 0)
    }

    mutating func scan(_ bytes: UnsafePointer<UInt8>, _ length: Int, into slots: UnsafeMutablePointer<UInt16>) -> Int {
        var index = 0
        while index < length {
            let byte = bytes[index]
            let digit = byte &- 0x30
            if digit < 10 {
                value = min(65_535, value * 10 + UInt32(digit))
                hasDigit = true
            } else if byte == 0x3a || byte == 0x3b {
                if count < 24 {
                    slots[count] = UInt16(value)
                    if byte == 0x3a { colons |= 1 << count }
                    count += 1
                    value = 0
                    hasDigit = false
                }
            } else {
                break
            }
            index += 1
        }
        return index
    }

    // An empty slot following a separator stays implicit at the final, just
    // as it does when the same final arrives in a later PTY read.
    mutating func finish(into slots: UnsafeMutablePointer<UInt16>) -> Bool {
        guard count < 24 else { return false }
        if hasDigit {
            slots[count] = UInt16(value)
            count += 1
        }
        return true
    }
}
