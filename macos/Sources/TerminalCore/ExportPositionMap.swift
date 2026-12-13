import Darwin

// Each committed byte has a packed page-local coordinate. A separate ordered
// run list identifies its page, including when several empty pages share an offset.
nonisolated struct ExportPositionMap {
    struct Run {
        let offset: Int
        let node: PageChain.Page
    }

    var points: UnsafeMutablePointer<UInt64>?
    var count = 0
    var pointCapacity = 0
    var runs: UnsafeMutablePointer<Run>?
    var runCount = 0
    var runCapacity = 0

    func position(at offset: Int) -> PagePosition? {
        guard offset >= 0, offset < count, let runs, runCount > 0 else { return nil }
        var first = 0
        var end = runCount
        while first + 1 < end {
            let mid = first + (end - first) / 2
            if runs[mid].offset <= offset { first = mid } else { end = mid }
        }
        let word = points![offset]
        guard let row = UInt16(exactly: word >> 32) else { return nil }
        return .init(node: runs[first].node, y: row, x: UInt16(truncatingIfNeeded: word), garbage: false)
    }

    mutating func begin(_ node: PageChain.Page) -> Bool {
        if runCount > 0 && runs![runCount - 1].node == node { return true }
        guard Self.reserve(&runs, capacity: &runCapacity, used: runCount, adding: 1) else { return false }
        (runs! + runCount).initialize(to: .init(offset: count, node: node))
        runCount += 1
        return true
    }

    mutating func append(_ pin: PagePosition, count amount: Int) -> Bool {
        if amount == 0 { return true }
        guard begin(pin.node!),
              Self.reserve(&points, capacity: &pointCapacity, used: count, adding: amount) else { return false }
        let word = UInt64(pin.y) << 32 | UInt64(pin.x)
        (points! + count).initialize(repeating: word, count: amount)
        count += amount
        return true
    }

    mutating func release() {
        free(points)
        free(runs)
        self = .init()
    }

    fileprivate static func reserve<T>(_ base: inout UnsafeMutablePointer<T>?, capacity: inout Int, used: Int, adding additional: Int) -> Bool {
        guard additional >= 0, additional <= Int.max / MemoryLayout<T>.stride - used else { return false }
        let required = used + additional
        if required <= capacity { return true }
        let limit = Int.max / MemoryLayout<T>.stride
        let next = min(limit, max(required, capacity + capacity / 2 + 16))
        let stride = MemoryLayout<T>.stride
        guard let buffer = realloc(base, next * stride) else { return false }
        base = buffer.bindMemory(to: T.self, capacity: next)
        capacity = next
        return true
    }
}

nonisolated struct ExportSink {
    var context: UnsafeMutableRawPointer?
    var ranges: UnsafePointer<UInt32>?
    var rangeCount = 0
    var palette: UnsafePointer<UInt32>?
    var foreground: UInt32 = 0x1000000
    var background: UInt32 = 0x1000000
    var format: UInt8 = 0
    var map: UnsafeMutablePointer<ExportPositionMap>?
    var replacement: PageReplacement!
    var write: ((UnsafeMutableRawPointer?, UnsafePointer<UInt8>?, UnsafePointer<UInt64>?, Int) -> Bool)!

    // Reserve before writing. A failed sink must leave the failed batch's
    // positions unpublished, while earlier successful batches remain readable.
    func writeBatch(_ bytes: UnsafePointer<UInt8>, positions: UnsafePointer<UInt64>?, count n: Int) -> Bool {
        guard let map else { return write(context, bytes, positions, n) }
        let used = map.pointee.count
        guard ExportPositionMap.reserve(&map.pointee.points, capacity: &map.pointee.pointCapacity, used: used, adding: n),
              write(context, bytes, positions, n) else { return false }
        (map.pointee.points! + used).initialize(from: positions!, count: n)
        map.pointee.count += n
        return true
    }
}
