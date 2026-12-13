/// A zero-based column bitmap. The terminal owns its storage across cursor moves.
nonisolated struct TerminalTabStops {
    let bytes: UnsafeMutableBufferPointer<UInt8>

    func set(_ column: Int, enabled: Bool) {
        let mask = UInt8(1) << (column % 8)
        if enabled {
            bytes[column / 8] |= mask
        } else {
            bytes[column / 8] &= ~mask
        }
    }

    func reset(columns: Int, interval: Int) {
        bytes.update(repeating: 0)
        guard interval > 0, columns > 1 else { return }
        for column in stride(from: interval, to: columns - 1, by: interval) {
            set(column, enabled: true)
        }
    }

    /// Search inclusively in either direction, skipping empty bytes.
    static func find(in bytes: UnsafePointer<UInt8>, from start: Int, through end: Int) -> Int? {
        let forward = start <= end
        var index = start / 8
        let last = end / 8
        var bits = bytes[index] & (forward ? UInt8.max << (start % 8) : UInt8.max >> (7 - start % 8))
        while true {
            if bits != 0 {
                let bit = forward ? bits.trailingZeroBitCount : 7 - bits.leadingZeroBitCount
                let column = index * 8 + bit
                return (forward ? column <= end : column >= end) ? column : nil
            }
            if index == last { return nil }
            index += forward ? 1 : -1
            bits = bytes[index]
        }
    }
}

nonisolated extension ActiveScreenCursor {
    static func tab(_ cursor: Cursor, stops: UnsafePointer<UInt8>, region: CursorRegion, origin: Bool, forward: Bool, count: UInt16) {
        let start = Int(cursor.pointee.x)
        let limit = forward ? Int(region.right) : (origin ? Int(region.left) : 0)
        guard forward ? start < limit : start > limit else { return }
        let step = forward ? 1 : -1
        var column = start
        for _ in 0..<count {
            column = TerminalTabStops.find(in: stops, from: column + step, through: limit) ?? limit
            if column == limit { break }
        }
        Self.step(cursor, by: Int32(column - start))
    }
}
