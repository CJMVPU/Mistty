import Darwin

// Rows hold relative cell offsets, so rotating headers keeps the cell storage
// and its style, hyperlink and grapheme ownership in the same physical page.
nonisolated enum ScreenRowRotation {
    static func up(_ rows: UnsafeMutablePointer<UInt64>, count: Int) {
        guard count > 1 else { return }
        let first = rows.pointee
        memmove(rows, rows + 1, (count - 1) * MemoryLayout<UInt64>.stride)
        rows[count - 1] = first
    }

    static func down(_ rows: UnsafeMutablePointer<UInt64>, count: Int) {
        guard count > 1 else { return }
        let last = rows[count - 1]
        memmove(rows + 1, rows, (count - 1) * MemoryLayout<UInt64>.stride)
        rows.pointee = last
    }

    static func shiftPins(_ pins: UnsafePointer<TrackedPinStorage>, in node: PageChain.Page,
                          first: UInt16, last: UInt16, except: UnsafeRawPointer? = nil) {
        let store = pins.pointee
        for index in 0..<store.count {
            let pin = store.items[index]!
            guard UnsafeRawPointer(pin) != except, pin.pointee.node == UnsafeMutableRawPointer(node),
                  pin.pointee.y >= first, pin.pointee.y <= last else { continue }
            if pin.pointee.y == 0 { pin.pointee.x = 0 } else { pin.pointee.y -= 1 }
        }
    }
}
