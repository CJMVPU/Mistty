import Darwin

// OSC titles and directories are arbitrary bytes. Keep a trailing C sentinel
// and reuse capacity across empty values and RIS. The new value may be a slice
// of the current one, so publish a larger allocation only after copying.
nonisolated extension TerminalTextStorage {
    mutating func replace(_ source: UnsafePointer<UInt8>, length count: Int, heap: TerminalBufferHeap) -> Bool {
        guard count > 0 else {
            length = 0
            return count == 0
        }
        guard count < Int.max else { return false }
        let required = count + 1
        if required > capacity {
            let growth = capacity <= Int.max / 2 ? capacity * 2 : capacity
            let newCapacity = max(required, growth)
            guard let replacement = heap.allocate(newCapacity) else { return false }
            memcpy(replacement, source, count)
            replacement[count] = 0
            if let bytes { heap.release(bytes, capacity) }
            bytes = replacement
            capacity = newCapacity
        } else {
            memmove(bytes!, source, count)
            bytes![count] = 0
        }
        length = count
        return true
    }

    mutating func close(_ heap: TerminalBufferHeap) {
        if let bytes { heap.release(bytes, capacity) }
        self = .init()
    }
}
