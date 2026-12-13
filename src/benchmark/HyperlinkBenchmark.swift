import GhosttyKit
import Darwin

enum HyperlinkBenchmark {
    static func run(_ options: Arguments) throws {
        try options.validate(["entries", "loops", "load-percent", "mode"])
        let entries = try options.number("entries", UInt16(4096))
        let loops = try options.number("loops", UInt16(1))
        let load = try options.number("load-percent", UInt8(100), minimum: 0)
        let mode = try options.value("mode", "churn", allowed: ["lookup", "churn"])
        guard entries >= 16, entries.nonzeroBitCount == 1,
              let bytes = UInt16(exactly: Int(entries / 16) * MemoryLayout<PhysicalHyperlinkItem>.stride) else {
            throw ReplayError("Expected a power of two >= 16 fitting a single page")
        }
        let count = max(1, Int(entries) * min(100, Int(load)) / 100)
        var capacity = HistoryCapacity.empty
        capacity.cols = entries
        capacity.rows = 1
        capacity.hyperlink_bytes = bytes
        var header = PhysicalPageHeader()
        guard ScreenPageHeader.create(at: &header, capacity: capacity) == 0 else { throw ReplayError("Failed to allocate page") }
        defer { ScreenPageHeader.destroy(&header) }
        try withUnsafeMutablePointer(to: &header) { pointer in
            let view = HistoryPageView(borrowing: pointer)
            let map = PageHyperlinks(base: view.memory, store: view.range.hyperlinks)
            let interner = PageHyperlinkInterner(base: view.memory, store: view.links)
            let key = Array("https://example.com/benchmark".utf8).withUnsafeBytes {
                interner.acquire(uri: $0.baseAddress!, length: $0.count, explicit: nil, payload: 1, preferred: 0)
            }
            guard let id = UInt16(exactly: key), id != 0 else { throw ReplayError("Failed to intern link") }
            let start = pointer.pointee.cells
            func add(_ offset: UInt32) throws {
                map.retain(id)
                guard map.set(offset, row: view.headers, id: id) else { throw ReplayError("Insufficient cell map capacity") }
            }
            for x in 0..<count { try add(start + UInt32(x * 8)) }
            let interval = ReplayInterval(options.action)
            defer { interval.end() }
            let begin = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            for _ in 0..<loops {
                for x in 0..<count {
                    let offset = start + UInt32(x * 8)
                    if mode == "lookup" {
                        guard map.map.lookup(offset) == id else { throw ReplayError("Lost hyperlink at \(x)") }
                    } else {
                        map.clear(offset)
                        try add(offset)
                    }
                }
            }
            let elapsed = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - begin
            guard map.map.size.pointee == count else { throw ReplayError("Cell map size changed") }
            print("hyperlink-map mode=\(mode) entries=\(count) loops=\(loops) elapsed_ns=\(elapsed)")
        }
    }
}
