import Darwin

/// Capture under the grid lock. Scan only the copied bytes and cell coordinates
/// on the search worker. The next capture reuses the same allocation.
nonisolated final class TerminalPageMatcher {
    struct Hit: Equatable {
        let firstX: UInt16
        let firstY: UInt16
        let lastX: UInt16
        let lastY: UInt16
        let span: Int
    }

    private let needle: UnsafeMutablePointer<UInt8>
    private let length: Int
    private let multiline: Bool
    private var skips = [UInt8](repeating: 0, count: 256)
    private let allocate: (Int) -> UnsafeMutableRawPointer?

    // One slab with a UInt32 position per byte followed by the UTF-8 bytes.
    // Page ends are exclusive. An empty page still contributes to a hit's span.
    private var storage: UnsafeMutableRawPointer?
    private var capacity = 0
    private var count = 0
    private var ends = [Int]()
    private var cells: UnsafeMutablePointer<UInt32> { storage!.assumingMemoryBound(to: UInt32.self) }
    private var text: UnsafeMutablePointer<UInt8> { (storage! + capacity * 4).assumingMemoryBound(to: UInt8.self) }

    init?(query: UnsafeBufferPointer<UInt8>, allocate: @escaping (Int) -> UnsafeMutableRawPointer? = { malloc($0) }) {
        guard !query.isEmpty, let memory = allocate(query.count) else { return nil }
        self.allocate = allocate
        length = query.count
        multiline = query.contains(10)
        needle = memory.bindMemory(to: UInt8.self, capacity: query.count)
        needle.initialize(from: query.baseAddress!, count: length)
        prepareTerminalSearch(needle, length, &skips)
    }

    deinit {
        free(needle)
        free(storage)
    }

    private func reserve(_ required: Int) -> Bool {
        guard required > capacity else { return true }
        let next = max(required, max(4096, capacity * 2))
        guard next <= Int.max / 5, let memory = allocate(next * 5) else { return false }
        let positions = memory.bindMemory(to: UInt32.self, capacity: next)
        let bytes = (memory + next * 4).bindMemory(to: UInt8.self, capacity: next)
        if count > 0 {
            positions.initialize(from: cells, count: count)
            bytes.initialize(from: text, count: count)
        }
        free(storage)
        storage = memory
        capacity = next
        return true
    }

    private func append(_ bytes: UnsafePointer<UInt8>, points: UnsafePointer<UInt64>?, size: Int) -> Bool {
        guard size > 0 else { return true }
        guard let points, size <= Int.max - count, reserve(count + size) else { return false }
        (text + count).initialize(from: bytes, count: size)
        let positions = cells + count
        for index in 0..<size {
            let point = points[index]
            (positions + index).initialize(to: UInt32(truncatingIfNeeded: point >> 16) | UInt32(point & 0xffff))
        }
        count += size
        return true
    }

    /// Capture the starting page and only the lookahead needed for the final
    /// possible match. A hard break terminates single-line queries.
    func capture(_ source: PageChain.Page, in view: SurfaceTextView) -> Int? {
        count = 0
        ends.removeAll(keepingCapacity: true)
        var node = source
        var wrapped = false
        repeat {
            let captured = view.pages.reader.pointee.withPreservedPage(node, allocator: view.pages.allocator) { header in
                let page = header.pointee
                wrapped = page.rowHeaders[Int(page.size.rows) - 1] & (1 << 32) != 0
                let source = TerminalPageText(context: UnsafeMutableRawPointer(node), memory: page.memory.memory,
                    rows: page.rowHeaders, ranges: nil, rangeCount: 0,
                    graphemes: .init(base: page.memory.memory, layout: page.grapheme_map), replacement: nil)
                var options = PageTextOptions(columns: page.size.cols, rows: page.size.rows, unwrap: true, trackPoints: true)
                return source.format(&options, trailingNewline: !wrapped, write: self.append)
            }
            guard captured == true else {
                count = 0
                ends.removeAll(keepingCapacity: true)
                return nil
            }
            ends.append(count)
            guard count > 0, count - ends[0] < length - 1, wrapped || multiline, let next = node.pointee.next else { break }
            node = next
        } while true
        return ends.count - 1
    }

    func matches() -> [Hit] {
        guard let limit = ends.first, limit > 0, count >= length else { return [] }
        var hits = [Hit]()
        var cursor = 0
        var lastPage = 0
        while cursor < limit && cursor <= count - length {
            let offset = findTerminalSearch(text + cursor, count - cursor, nil, 0, needle, length, skips)
            guard offset >= 0 else { break }
            let start = cursor + offset
            guard start < limit else { break }
            let end = start + length - 1
            while end >= ends[lastPage] { lastPage += 1 }
            let first = cells[start]
            let last = cells[end]
            hits.append(.init(firstX: UInt16(truncatingIfNeeded: first), firstY: UInt16(first >> 16),
                              lastX: UInt16(truncatingIfNeeded: last), lastY: UInt16(last >> 16), span: lastPage))
            cursor = start + 1
        }
        return hits
    }
}
