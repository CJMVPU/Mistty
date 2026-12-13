// Xoshiro256++ with SplitMix64 initialization. Preserve the byte stream and
// the 8-bit vs. 64-bit bounded draws of the original resize corpus.
struct CorpusRandom {
    private var state: (UInt64, UInt64, UInt64, UInt64)

    init(seed: UInt64) {
        var seed = seed
        func split() -> UInt64 {
            seed &+= 0x9e3779b97f4a7c15
            var z = seed
            z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
            z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
            return z ^ (z >> 31)
        }
        state = (split(), split(), split(), split())
    }

    mutating func next() -> UInt64 {
        let sum = state.0 &+ state.3
        let value = (sum << 23 | sum >> 41) &+ state.0
        let shifted = state.1 << 17
        state.2 ^= state.0
        state.3 ^= state.1
        state.1 ^= state.2
        state.0 ^= state.3
        state.2 ^= shifted
        state.3 = state.3 << 45 | state.3 >> 19
        return value
    }

    mutating func below<T: FixedWidthInteger & UnsignedInteger>(_ limit: T) -> T where T.Magnitude == T {
        let threshold = (0 &- limit) % limit
        while true {
            let product = T(truncatingIfNeeded: next()).multipliedFullWidth(by: limit)
            if product.low >= threshold { return product.high }
        }
    }
}
