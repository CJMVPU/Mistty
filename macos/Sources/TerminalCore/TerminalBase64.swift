/// Kitty images accept ASCII whitespace and unpadded tails. OSC 52 rejects
/// whitespace and Kitty clipboard writes also require complete four-byte groups.
nonisolated enum TerminalBase64 {
    enum Policy: UInt8 { case image, selection, clipboard, chunk }

    private static let alphabet: [UInt8] = {
        var table = [UInt8](repeating: 255, count: 256)
        for (index, key) in "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8.enumerated() {
            table[Int(key)] = UInt8(index)
        }
        return table
    }()

    static func decode(_ bytes: UnsafeMutableBufferPointer<UInt8>) -> Int? {
        var carry: UInt32 = 0
        return decode(UnsafeBufferPointer(bytes), into: bytes, policy: .image, carry: &carry)
    }

    // A chunk can end after any of the four characters, even between two
    // padding bytes. Store the sextets above the low byte of the carry word.
    static func decode(_ input: UnsafeBufferPointer<UInt8>, into output: UnsafeMutableBufferPointer<UInt8>,
                       policy: Policy, carry: inout UInt32) -> Int? {
        var used = Int(carry & 3)
        var padding = Int((carry >> 2) & 3)
        var word = carry >> 8
        var written = 0
        var ended = false

        for byte in input {
            let value = alphabet[Int(byte)]
            if value == 255 {
                switch byte {
                case 9, 10, 12, 13, 32:
                    guard policy == .image else { return nil }
                    continue
                case 61 where used >= 2: padding += 1
                default: return nil
                }
            } else if padding != 0 { return nil }
            guard !ended else { return nil }
            word = (word << 6) | (value == 255 ? 0 : UInt32(value))
            used += 1
            if used == 4 {
                guard written + 3 - padding <= output.count else { return nil }
                output[written] = UInt8(truncatingIfNeeded: word >> 16)
                if padding < 2 { output[written + 1] = UInt8(truncatingIfNeeded: word >> 8) }
                if padding == 0 { output[written + 2] = UInt8(truncatingIfNeeded: word) }
                written += 3 - padding
                ended = padding != 0
                used = 0
                word = 0
                padding = 0
            }
        }
        if policy == .chunk {
            carry = (word << 8) | UInt32(used | (padding << 2))
        } else if used > 0 {
            guard policy != .clipboard, used > 1, padding == 0, written + used - 1 <= output.count else { return nil }
            word <<= (4 - used) * 6
            output[written] = UInt8(truncatingIfNeeded: word >> 16)
            if used == 3 { output[written + 1] = UInt8(truncatingIfNeeded: word >> 8) }
            written += used - 1
        }
        return written
    }
}
