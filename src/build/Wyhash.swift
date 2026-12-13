// Preserve the zero-seed Wyhash used for SSH terminfo keys and benchmark reports.
func wyhash(_ data: UnsafeRawBufferPointer) -> String {
    let secret: [UInt64] = [0xa0761d6478bd642f, 0xe7037ed1a0b428db, 0x8ebc6af09c88c6e3, 0x589965cc75374cc3]
    func mix(_ a: UInt64, _ b: UInt64) -> UInt64 {
        let product = a.multipliedFullWidth(by: b)
        return product.high ^ product.low
    }
    func read(_ offset: Int) -> UInt64 {
        data.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
    }
    var states = Array(repeating: mix(secret[0], secret[1]), count: 3)
    var offset = 0
    while offset + 48 < data.count {
        for lane in 0..<3 {
            let start = offset + lane * 16
            states[lane] = mix(read(start) ^ secret[lane + 1], read(start + 8) ^ states[lane])
        }
        offset += 48
    }
    var hash = states.reduce(0, ^)
    while offset + 16 < data.count {
        hash = mix(read(offset) ^ secret[1], read(offset + 8) ^ hash)
        offset += 16
    }
    let a, b: UInt64
    if data.count > 16 {
        a = read(data.count - 16)
        b = read(data.count - 8)
    } else if data.count >= 4 {
        func word(_ offset: Int) -> UInt64 {
            UInt64(data.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
        }
        let end = data.count - 4
        let quarter = (data.count >> 3) << 2
        a = word(0) << 32 | word(quarter)
        b = word(end) << 32 | word(end - quarter)
    } else {
        a = data.isEmpty ? 0 : UInt64(data[0]) << 16 | UInt64(data[data.count / 2]) << 8 | UInt64(data[data.count - 1])
        b = 0
    }
    let tail = (a ^ secret[1]).multipliedFullWidth(by: b ^ hash)
    return String(mix(tail.low ^ secret[0] ^ UInt64(data.count), tail.high ^ secret[1]), radix: 16)
}
