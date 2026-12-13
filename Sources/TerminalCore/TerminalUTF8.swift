// For each little-endian word, flag ESC and (in the ASCII pass) non-ASCII bytes.
// Subtracting one in each byte detects zero after XOR with ESC. A borrow may
// mark an additional later lane, but the first marked byte is always exact.
@inline(__always)
private nonisolated func stopBits(_ bits: UInt64, asciiOnly: Bool) -> UInt64 {
    let x = bits ^ 0x1b1b1b1b1b1b1b1b
    let matches = (x &- 0x0101010101010101) & ~x
    let high = asciiOnly ? (bits | matches) : matches
    return high & 0x8080808080808080
}

@inline(__always)
private nonisolated func firstStop(in bytes: SIMD16<UInt8>, asciiOnly: Bool) -> Int? {
    let words = unsafeBitCast(bytes, to: SIMD2<UInt64>.self)
    let low = stopBits(words[0], asciiOnly: asciiOnly)
    let high = stopBits(words[1], asciiOnly: asciiOnly)
    guard (low | high) != 0 else { return nil }
    return low == 0 ? 8 + high.trailingZeroBitCount / 8 : low.trailingZeroBitCount / 8
}

// Widen four lanes at a time to match the 128-bit arm64 vector stores.
@inline(__always)
nonisolated func widenTerminalASCII(_ bytes: SIMD16<UInt8>, _ output: UnsafeMutablePointer<UInt32>) {
    let destination = UnsafeMutableRawPointer(output)
    typealias Quad = SIMD4<UInt32>
    destination.storeBytes(of: Quad(truncatingIfNeeded: bytes.lowHalf.lowHalf), as: Quad.self)
    (destination + 16).storeBytes(of: Quad(truncatingIfNeeded: bytes.lowHalf.highHalf), as: Quad.self)
    (destination + 32).storeBytes(of: Quad(truncatingIfNeeded: bytes.highHalf.lowHalf), as: Quad.self)
    (destination + 48).storeBytes(of: Quad(truncatingIfNeeded: bytes.highHalf.highHalf), as: Quad.self)
}

@inline(__always)
private nonisolated func sequenceLength(_ lead: UInt8) -> Int {
    if lead < 0xe0 { return 2 }
    return lead < 0xf0 ? 3 : 4
}

/// Decode four adjacent non-ASCII scalars with the same width. Validate
/// the entire group before writing. Mixed runs, partial reads and malformed
/// sequences fall through to the maximal-subpart decoder below.
@inline(__always)
private nonisolated func decodeQuad(_ source: UnsafePointer<UInt8>, _ destination: UnsafeMutablePointer<UInt32>) -> Int {
    typealias Quad = SIMD4<UInt32>
    let bytes = UnsafeRawPointer(source).loadUnaligned(as: SIMD16<UInt8>.self)
    let lead = bytes[0]
    let result: Quad
    let width: Int
    switch lead {
    case 0xc2...0xdf:
        let pairs = SIMD4<UInt32>(truncatingIfNeeded: unsafeBitCast(bytes.lowHalf, to: SIMD4<UInt16>.self))
        guard (pairs & 0xc0e0) == Quad(repeating: 0x80c0), (pairs & 0x1f).min() >= 2 else { return 0 }
        result = ((pairs & 31) &<< 6) | ((pairs &>> 8) & 63)
        width = 2
    case 0xe0...0xef:
        let first = Quad(UInt32(bytes[0]), UInt32(bytes[3]), UInt32(bytes[6]), UInt32(bytes[9]))
        let second = Quad(UInt32(bytes[1]), UInt32(bytes[4]), UInt32(bytes[7]), UInt32(bytes[10]))
        let third = Quad(UInt32(bytes[2]), UInt32(bytes[5]), UInt32(bytes[8]), UInt32(bytes[11]))
        guard (first & 0xf0) == Quad(repeating: 0xe0),
              ((second ^ 0x80) | (third ^ 0x80)).max() < 64 else { return 0 }
        result = ((first & 15) &<< 12) | ((second & 63) &<< 6) | (third & 63)
        guard result.min() >= 0x800, (result &- 0xd800).min() >= 0x800 else { return 0 }
        width = 3
    case 0xf0...0xf4:
        let words = unsafeBitCast(bytes, to: Quad.self)
        guard (words & 0xc0c0c0f8) == Quad(repeating: 0x808080f0) else { return 0 }
        let high = ((words & 7) &<< 18) | ((words & 0x3f00) &<< 4)
        let low = ((words &>> 10) & 0xfc0) | (words &>> 24 & 63)
        result = high | low
        guard result.min() >= 0x10000, result.max() <= 0x10ffff else { return 0 }
        width = 4
    default: return 0
    }
    UnsafeMutableRawPointer(destination).storeBytes(of: result, as: Quad.self)
    return width * 4
}

/// Decode the ground-state text of a PTY read. ESC belongs to the control parser.
/// The caller supplies one output slot per input byte. An incomplete, still-valid
/// trailing sequence stays unread so the stream can resume it with the next chunk.
public nonisolated func decodeTerminalUTF8(
    _ input: UnsafePointer<UInt8>, _ count: Int,
    _ output: UnsafeMutablePointer<UInt32>, _ decoded: UnsafeMutablePointer<Int>
) -> Int {
    var offset = 0
    // Widen ASCII directly into the caller's buffer without a second validation pass.
    while count - offset >= 16 {
        let bytes = UnsafeRawPointer(input + offset).loadUnaligned(as: SIMD16<UInt8>.self)
        // The output has room for count scalars. Lanes past a stop are scratch.
        widenTerminalASCII(bytes, output + offset)
        if let stop = firstStop(in: bytes, asciiOnly: true) {
            offset += stop
            break
        }
        offset += 16
    }
    while offset < count {
        let byte = input[offset]
        if byte >= 0x80 { break }
        if byte == 0x1b {
            decoded.pointee = offset
            return offset
        }
        output[offset] = UInt32(byte)
        offset += 1
    }
    if offset == count {
        decoded.pointee = offset
        return offset
    }

    var end = offset
    while count - end >= 16 {
        let bytes = UnsafeRawPointer(input + end).loadUnaligned(as: SIMD16<UInt8>.self)
        if let stop = firstStop(in: bytes, asciiOnly: false) {
            end += stop
            break
        }
        end += 16
    }
    while end < count && input[end] != 0x1b { end += 1 }
    var written = offset
    while offset < end {
        let lead = input[offset]
        if end - offset >= 16 {
            if lead < 0x80 {
                let bytes = UnsafeRawPointer(input + offset).loadUnaligned(as: SIMD16<UInt8>.self)
                let length = firstStop(in: bytes, asciiOnly: true) ?? 16
                widenTerminalASCII(bytes, output + written)
                written += length
                offset += length
                continue
            }
            let length = decodeQuad(input + offset, output + written)
            if length != 0 {
                offset += length
                written += 4
                continue
            }
        }
        if lead < 0x80 {
            output[written] = UInt32(lead)
            offset += 1
        } else if lead < 0xc2 || lead > 0xf4 {
            output[written] = 0xfffd
            offset += 1
        } else {
            let length = sequenceLength(lead)
            // Unicode Table 3-7 excludes overlong encodings, surrogates and values above U+10FFFF.
            let bounds = continuationBounds(lead)
            var scalar = UInt32(lead & (0x7f >> length))
            var next = offset + 1
            let finish = offset + length
            while next < finish && next < end {
                let byte = input[next]
                if byte < 0x80 || byte > 0xbf { break }
                if next == offset + 1 && !bounds.contains(byte) { break }
                scalar = (scalar << 6) | UInt32(byte & 0x3f)
                next += 1
            }
            if next < finish && next == end && end == count { break }
            // One replacement per maximal subpart; reprocess the first unrelated byte.
            output[written] = next == finish ? scalar : 0xfffd
            offset = next
        }
        written += 1
    }
    decoded.pointee = written
    return offset
}

// A partial scalar and its next continuation bounds fit in one word. A
// rejected continuation emits U+FFFD and leaves that byte for the next step.
public nonisolated func stepTerminalUTF8(_ state: UnsafeMutablePointer<UInt32>, _ byte: UInt8) -> UInt32 {
    let word = state.pointee
    if word == 0 {
        if byte < 0x80 { return UInt32(byte) }
        guard (0xc2...0xf4).contains(byte) else { return 0xfffd }
        let remaining = sequenceLength(byte) - 1
        let initial = UInt32(byte & (0x7f >> (remaining + 1)))
        state.pointee = initial | UInt32(remaining) << 21 | UInt32(byte) << 23
        return .max
    }
    let lead = UInt8(word >> 23)
    guard continuationBounds(lead).contains(byte) else {
        state.pointee = 0
        return 0x8000_fffd
    }
    let value = ((word & 0x1f_ffff) << 6) | UInt32(byte & 0x3f)
    let remaining = ((word >> 21) & 3) - 1
    state.pointee = remaining == 0 ? 0 : value | remaining << 21
    return remaining == 0 ? value : .max
}

@inline(__always)
private nonisolated func continuationBounds(_ lead: UInt8) -> ClosedRange<UInt8> {
    let lower: UInt8 = lead == 0xe0 ? 0xa0 : (lead == 0xf0 ? 0x90 : 0x80)
    let upper: UInt8 = lead == 0xed ? 0x9f : (lead == 0xf4 ? 0x8f : 0xbf)
    return lower...upper
}

/// The high bit distinguishes C0/C1 controls from printable scalars.
@inline(__always)
nonisolated func terminalTextRun(_ output: UnsafePointer<UInt32>, from start: Int, count: Int) -> UInt16 {
    let mask: UInt32 = ~0x9f
    let control = output[start] & mask == 0
    var index = start + 1
    if !control {
        while index + 4 <= count {
            let words = UnsafeRawPointer(output + index).loadUnaligned(as: SIMD4<UInt32>.self) & mask
            if words[0] == 0 || words[1] == 0 || words[2] == 0 || words[3] == 0 { break }
            index += 4
        }
    }
    while index < count && (output[index] & mask == 0) == control { index += 1 }
    return UInt16(index) | (control ? 0x8000 : 0)
}
