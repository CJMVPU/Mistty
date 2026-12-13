// Page metadata uses one bit per fixed-size chunk. Small allocations stay in
// one word; large strings can span words. No bits change on failure.
nonisolated enum PageChunkBitmap {
    static func allocate(_ words: UnsafeMutableBufferPointer<UInt64>, count: Int, hint: inout Int) -> Int? {
        guard count > 0, hint < words.count, count <= (words.count - hint) * 64 else { return nil }
        var index = hint
        if count <= 64 {
            let mask = UInt64.max >> (64 - count)
            while index < words.count {
                let free = ~words[index]
                var starts = free
                var span = 1
                while span < count, starts != 0 {
                    let step = min(span, count - span)
                    starts &= starts >> step
                    span += step
                }
                if starts != 0 {
                    let bit = starts.trailingZeroBitCount
                    words[index] |= mask << bit
                    while hint < words.count, words[hint] == .max { hint += 1 }
                    return index * 64 + bit
                }
                index += 1
            }
        } else {
            while index < words.count {
                let freeEnd = words[index].leadingZeroBitCount
                guard freeEnd > 0 else { index += 1; continue }
                let first = (index + 1) * 64 - freeEnd
                var needed = count - freeEnd
                let startWord = index
                index += 1
                while needed > 64, index < words.count, words[index] == 0 {
                    needed -= 64
                    index += 1
                }
                guard index < words.count else { return nil }
                if needed <= words[index].trailingZeroBitCount {
                    words[startWord] |= UInt64.max << (64 - freeEnd)
                    for full in (startWord + 1)..<index { words[full] = .max }
                    words[index] |= UInt64.max >> (64 - needed)
                    while hint < words.count, words[hint] == .max { hint += 1 }
                    return first
                }
            }
        }
        return nil
    }

    static func release(_ words: UnsafeMutablePointer<UInt64>, start: Int, count: Int, hint: inout Int) {
        var index = start / 64
        var bit = start % 64
        var remaining = count
        hint = min(hint, index)
        while remaining > 0 {
            let used = min(remaining, 64 - bit)
            words[index] &= ~((UInt64.max >> (64 - used)) << bit)
            remaining -= used
            index += 1
            bit = 0
        }
    }
}
