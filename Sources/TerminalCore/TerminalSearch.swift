/// A search window can wrap physically even when its page text is logically
/// continuous. Both segments are borrowed until this lookup returns.
private nonisolated struct SearchText {
    let first: UnsafeBufferPointer<UInt8>
    let second: UnsafeBufferPointer<UInt8>

    subscript(_ index: Int) -> UInt8 {
        index < first.count ? first[index] : second[index - first.count]
    }
}

@inline(__always)
private nonisolated func searchByte(_ byte: UInt8) -> UInt8 {
    (65...90).contains(byte) ? byte + 32 : byte
}

/// Build the case-insensitive Horspool skip table once per query. A byte-sized
/// distance still makes progress on very long needles, and costs 256 bytes.
nonisolated func prepareTerminalSearch(
    _ needle: UnsafePointer<UInt8>, _ count: Int, _ skips: UnsafeMutablePointer<UInt8>
) {
    guard count > 0 else { return }
    skips.update(repeating: UInt8(clamping: count), count: 256)
    for index in 0..<(count - 1) {
        skips[Int(searchByte(needle[index]))] = UInt8(clamping: count - 1 - index)
    }
}

private nonisolated func contiguousMatch(
    _ bytes: UnsafeBufferPointer<UInt8>, needle: UnsafeBufferPointer<UInt8>, skips: UnsafePointer<UInt8>
) -> Int? {
    let last = bytes.count - needle.count
    guard last >= 0 else { return nil }
    let end = needle.count - 1
    let first = searchByte(needle[0])
    let final = searchByte(needle[end])
    let lanes: UInt64 = 0x0101_0101_0101_0101
    let lowBits = lanes * 0x7f
    let firstMask = (97...122).contains(first) ? lanes * 32 : 0
    let finalMask = (97...122).contains(final) ? lanes * 32 : 0
    let expectedHead = lanes * UInt64(first)
    let expectedTail = lanes * UInt64(final)
    let base = UnsafeRawPointer(bytes.baseAddress!)
    var index = 0
    if needle.count <= 32 {
        // Each byte in the word represents a possible start. Folding only the
        // letter we seek leaves punctuation and all non-ASCII bytes literal.
        while last - index >= 7 {
            let heads = base.loadUnaligned(fromByteOffset: index, as: UInt64.self)
            var mismatch = (heads | firstMask) ^ expectedHead
            if end != 0 {
                let tails = base.loadUnaligned(fromByteOffset: index + end, as: UInt64.self)
                mismatch |= (tails | finalMask) ^ expectedTail
            }
            // The addition stays inside each byte. Its high bit remains clear
            // exactly when the seven low bits are zero.
            var candidates = ~(((mismatch & lowBits) &+ lowBits) | mismatch | lowBits)
            while candidates != 0 {
                let candidate = index + candidates.trailingZeroBitCount / 8
                var pos = 1
                while pos < end && searchByte(bytes[candidate + pos]) == searchByte(needle[pos]) { pos += 1 }
                if pos >= end { return candidate }
                candidates &= candidates - 1
            }
            index += 8
        }
    }
    while index <= last {
        let byte = searchByte(bytes[index + end])
        if byte == final {
            var pos = 0
            while pos < end && searchByte(bytes[index + pos]) == searchByte(needle[pos]) { pos += 1 }
            if pos == end { return index }
        }
        index += Int(skips[Int(byte)])
    }
    return nil
}

// swiftlint:disable:next function_parameter_count
nonisolated func findTerminalSearch(
    _ first: UnsafePointer<UInt8>?, _ firstCount: Int, _ second: UnsafePointer<UInt8>?, _ secondCount: Int,
    _ needle: UnsafePointer<UInt8>, _ count: Int, _ skips: UnsafePointer<UInt8>
) -> Int {
    let limit = firstCount + secondCount - count
    guard count > 0 && limit >= 0 else { return -1 }
    let pattern = UnsafeBufferPointer(start: needle, count: count)
    let text = SearchText(first: .init(start: first, count: firstCount), second: .init(start: second, count: secondCount))
    if let match = contiguousMatch(text.first, needle: pattern, skips: skips) { return match }

    // Only the last count-1 starts in the first slice can cross the join.
    let end = count - 1
    let last = min(firstCount - 1, limit)
    var start = max(0, firstCount - end)
    while start <= last {
        let byte = searchByte(text[start + end])
        if byte == searchByte(needle[end]) {
            var index = 0
            while index < end && searchByte(text[start + index]) == searchByte(needle[index]) { index += 1 }
            if index == end { return start }
        }
        start += Int(skips[Int(byte)])
    }

    if let match = contiguousMatch(text.second, needle: pattern, skips: skips) { return firstCount + match }
    return -1
}
