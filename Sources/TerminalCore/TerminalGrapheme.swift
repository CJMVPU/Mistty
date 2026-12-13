// Unicode properties and the grapheme boundary transitions are generated from
// the same versioned tables used to measure terminal cell widths.
nonisolated enum TerminalGrapheme {
    enum Continuation: UInt8 { case separate, ignore, unchanged, wide, narrow }

    @inline(__always)
    static func boundary(_ previous: UInt16, _ next: UInt16, state: UInt16 = 0) -> UInt8 {
        transition(state | ((previous >> 3) & 31) << 3 | ((next >> 3) & 31) << 8)
    }

    static func continuation(base: UInt32, suffix: UnsafeBufferPointer<UInt32>, next: UInt32) -> Continuation {
        var previous = property(of: base)
        var state: UInt16 = 0
        // The cell may have been written before DEC 2027 was enabled. Consume
        // internal breaks too, so the next boundary uses the true final state.
        for scalar in suffix {
            let current = property(of: scalar & 0x1f_ffff)
            state = UInt16(boundary(previous, current, state: state) >> 1)
            previous = current
        }
        let candidate = property(of: next)
        guard boundary(previous, candidate, state: state) & 1 == 0 else { return .separate }
        if next == 0xfe0e || next == 0xfe0f {
            guard previous & (1 << 8) != 0 else { return .ignore }
            return next == 0xfe0f ? .wide : .narrow
        }
        return candidate & (1 << 2) == 0 ? .wide : .unchanged
    }
}
