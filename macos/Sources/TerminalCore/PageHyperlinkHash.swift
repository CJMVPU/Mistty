// Page images persist Wyhash buckets across a move or clone. Keys encode the
// tag, ID, and URI, with a native-width length after each string. Hash the
// fragments in place using a fixed block even for very long OSC 8 strings.
nonisolated struct PageHyperlinkHash {
    private static let secret0: UInt64 = 0xa0761d6478bd642f
    private static let secret1: UInt64 = 0xe7037ed1a0b428db
    private static let secret2: UInt64 = 0x8ebc6af09c88c6e3
    private static let secret3: UInt64 = 0x589965cc75374cc3
    private static let seed = mix(secret0, secret1)

    private let block: UnsafeMutableRawPointer
    private var first = seed
    private var second = seed
    private var third = seed
    private var buffered = 0
    private var length = 0

    static func value(_ entry: PhysicalHyperlinkEntry, base: UnsafeRawPointer) -> UInt64 {
        value(PageHyperlinkInput(entry: entry, base: base))
    }

    static func value(_ key: PageHyperlinkInput) -> UInt64 {
        withUnsafeTemporaryAllocation(byteCount: 48, alignment: 8) { scratch in
            var state = Self(block: scratch.baseAddress!)
            state.append(UInt8(key.explicit_id == nil ? 1 : 0))
            if let id = key.explicit_id {
                state.update(id, count: key.id_length)
                state.append(UInt64(key.id_length))
            } else {
                state.append(key.implicit_id)
            }
            state.update(key.uri, count: key.uri_length)
            state.append(UInt64(key.uri_length))
            return state.finish()
        }
    }

    private static func mix(_ left: UInt64, _ right: UInt64) -> UInt64 {
        let product = left.multipliedFullWidth(by: right)
        return product.low ^ product.high
    }

    private mutating func append<T: FixedWidthInteger>(_ word: T) {
        withUnsafePointer(to: word) { update($0, count: MemoryLayout<T>.size) }
    }

    private mutating func round(_ input: UnsafeRawPointer) {
        func lane(_ offset: Int, secret: UInt64, state: UInt64) -> UInt64 {
            let left = input.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
            let right = input.loadUnaligned(fromByteOffset: offset + 8, as: UInt64.self)
            return Self.mix(left ^ secret, right ^ state)
        }
        first = lane(0, secret: Self.secret1, state: first)
        second = lane(16, secret: Self.secret2, state: second)
        third = lane(32, secret: Self.secret3, state: third)
    }

    private mutating func update(_ input: UnsafeRawPointer, count: Int) {
        length += count
        if count <= 48 - buffered {
            (block + buffered).copyMemory(from: input, byteCount: count)
            buffered += count
            return
        }
        var offset = 0
        if buffered > 0 {
            offset = 48 - buffered
            (block + buffered).copyMemory(from: input, byteCount: offset)
            round(block)
        }
        while offset + 48 < count {
            round(input + offset)
            offset += 48
        }
        buffered = count - offset
        // The final 16 bytes may straddle the last rounded block and its tail.
        if buffered < 16, offset >= 48 {
            let previous = 16 - buffered
            (block + 48 - previous).copyMemory(from: input + offset - previous, byteCount: previous)
        }
        block.copyMemory(from: input + offset, byteCount: buffered)
    }

    private func finish() -> UInt64 {
        var left: UInt64
        var right: UInt64
        var state = first
        if length <= 16 {
            // Even a one-byte URI has its tag, ID, and 8-byte length suffix.
            let end = length - 4
            let quarter = (length >> 3) << 2
            func read(_ offset: Int) -> UInt64 { UInt64(block.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
            left = read(0) << 32 | read(quarter)
            right = read(end) << 32 | read(end - quarter)
        } else {
            state ^= second ^ third
            var index = 0
            while index + 16 < buffered {
                left = block.loadUnaligned(fromByteOffset: index, as: UInt64.self)
                right = block.loadUnaligned(fromByteOffset: index + 8, as: UInt64.self)
                state = Self.mix(left ^ Self.secret1, right ^ state)
                index += 16
            }
            if buffered < 16 {
                // The suffix was saved at the end of block by update.
                return withUnsafeTemporaryAllocation(byteCount: 16, alignment: 8) { scratch in
                    let tail = scratch.baseAddress!
                    let prefix = 16 - buffered
                    tail.copyMemory(from: block + 48 - prefix, byteCount: prefix)
                    (tail + prefix).copyMemory(from: block, byteCount: buffered)
                    return finish(tail.load(as: UInt64.self), tail.load(fromByteOffset: 8, as: UInt64.self), state: state)
                }
            }
            left = block.loadUnaligned(fromByteOffset: buffered - 16, as: UInt64.self)
            right = block.loadUnaligned(fromByteOffset: buffered - 8, as: UInt64.self)
        }
        return finish(left, right, state: state)
    }

    private func finish(_ left: UInt64, _ right: UInt64, state: UInt64) -> UInt64 {
        let product = (left ^ Self.secret1).multipliedFullWidth(by: right ^ state)
        return Self.mix(product.low ^ Self.secret0 ^ UInt64(length), product.high ^ Self.secret1)
    }
}
