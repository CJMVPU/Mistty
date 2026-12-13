import Foundation

enum SearchRegression {
    static func run() throws {
        try requestQueue()
        try pageBoundaries()
        try failureRecovery()
        try reflow()
        try history()
        try session()
    }

    private static func index(_ query: String) throws -> TerminalSearchIndex {
        guard let index = Array(query.utf8).withUnsafeBufferPointer({ TerminalSearchIndex(query: $0) }) else {
            throw ReplayError("Unable to create search for \(query)")
        }
        return index
    }

    @discardableResult
    private static func scan(_ search: TerminalSearchIndex, _ grid: TerminalGrid, expected: Int) throws -> Int {
        search.refresh(grid)
        var work = 0
        while !search.complete {
            guard let extra = search.capture(grid) else { throw ReplayError("Unable to capture page \(work)") }
            search.scan(overlap: extra)
            work += 1
        }
        search.finish(grid)
        try check(search.total == expected, "Expected \(expected) matches, found \(search.total)")
        return work
    }

    private static func requestQueue() throws {
        var failed = false
        let queue = SearchRequestQueue { failed ? nil : malloc($0) }
        func submit(_ query: String) -> SurfaceSearchResult {
            Array(query.utf8).withUnsafeBytes { queue.push(.query, $0.baseAddress, $0.count) }
        }
        func drain() -> [String] {
            var messages = [String]()
            _ = queue.drain { kind, bytes, count in
                let text = UnsafeRawBufferPointer(start: bytes, count: count)
                messages.append(kind == .query ? String(decoding: text, as: UTF8.self) : String(describing: kind))
                return 0
            }
            return messages
        }
        for number in 0..<1000 {
            try check(submit("query \(number)") == .performed && queue.count == 1, "Burst coalescing")
        }
        let large = String(repeating: "新", count: 1000)
        failed = true
        try check(submit(large) == .outOfMemory && queue.push(.next, nil, 0) == .outOfMemory, "Queue allocation")
        failed = false
        try check(queue.push(.previous, nil, 0) == .performed && submit("short") == .performed &&
                  submit(large) == .performed && queue.count == 3, "Query replacement after a barrier")
        try check(drain() == ["query 999", "previous", large], "Pending query was lost")
        for i in 0..<65 {
            try check(queue.push(i % 2 == 0 ? .next : .previous, nil, 0) == .performed, "Navigation enqueue")
        }
        try check(drain().count == 32 && queue.count == 33 && drain().count == 32 && drain() == ["next"], "Batch limit")
        _ = submit("fails")
        _ = queue.push(.next, nil, 0)
        _ = submit("retained")
        let failure = queue.drain { _, _, _ in 17 }
        try check(failure == 17 && drain() == ["retained"], "Failed query consumed unrelated requests")
        queue.close()
        try check(submit("after close") == .stopped && queue.count == 0, "Closed queue")
    }

    private static func pageBoundaries() throws {
        let width: UInt16 = 513
        let height = HistoryPageChain.standardCapacity(width: width).rows
        let replay = try ReplayGrid(columns: width, rows: height * 3)
        let grid = replay.grid
        let bytes = Int(width) * Int(height)
        let first = String(repeating: ".", count: bytes - 2)
        let second = String(repeating: "-", count: bytes - 3)
        replay.feed(Data((first + "aBaBa" + second + "z").utf8), chunk: 17)
        for (query, expected) in [("ABA", 2), ("BaB", 1), ("aBaBa", 1), ("aba\nba", 0),
                                  ("BaBa" + second + "z", 1), ("no match", 0)] {
            let search = try index(query)
            defer { search.close(grid) }
            try scan(search, grid, expected: expected)
            let visible = search.paint()
            try check(visible.matches.filter(\.last).count == expected && !search.needsPaint, "Visible hits \(query.count)")
            try check(search.navigate(1, grid: grid) == (expected != 0), "Initial selection")
            if expected == 0 { continue }
            try check(search.selected == 0, "Newest match")
            try check(search.navigate(-1, grid: grid) && search.selected == expected - 1, "Wrap to oldest")
            let chunks = search.paint().selected
            let span = query.count > bytes ? 3 : 2
            try check(chunks.count == span && chunks.last?.last == true && !chunks[0].last, "Hit across \(span) pages")
            try check(chunks[0].start == height - 1 && chunks[0].end == height && chunks[1].start == 0, "Page edges")
            try check(search.navigate(1, grid: grid) && search.selected == 0, "Wrap to newest")
        }
        replay.feed(Data("\u{1b}[2J\u{1b}[H".utf8))
        let boundary = String(repeating: "\r\n", count: Int(height) - 1)
        replay.feed(Data((boundary + "最后\r\nnext").utf8), chunk: 1)
        for (query, expected) in [("后next", 0), ("后\nnext", 1), ("后\nNEXT", 1)] {
            let search = try index(query)
            defer { search.close(grid) }
            try scan(search, grid, expected: expected)
            let parts = search.paint().matches
            if expected > 0 {
                try check(parts.count == 2 && parts[0].left == 2 && parts[1].right == 3, "UTF-8 hard break positions")
            }
        }
    }

    private static func failureRecovery() throws {
        let replay = try ReplayGrid(columns: 512, rows: 32)
        replay.feed(Data((String(repeating: "a", count: 512 * 24) + "tail").utf8))
        let view = replay.grid.textView()
        let node = view.grid.pointee.pages.first!
        var attempts = 0
        var failAt = 1
        func make() -> TerminalPageMatcher? {
            Array("aaa".utf8).withUnsafeBufferPointer { query in
                TerminalPageMatcher(query: query) { size in
                    attempts += 1
                    return attempts == failAt ? nil : malloc(size)
                }
            }
        }
        try check(make() == nil, "Needle allocation failure")
        failAt = 4
        guard let matcher = make() else { throw ReplayError("Needle retry") }
        try check(matcher.capture(node, in: view) == nil && matcher.matches().isEmpty, "Partial capture rollback")
        try check(matcher.capture(node, in: view) != nil, "Recover after page allocation failure")
        let hits = matcher.matches()
        try check(hits.count > 4096 && hits.first?.firstX == 0 && hits.first?.lastX == 2, "Dense overlapping matches")
        let baseline = attempts
        for _ in 0..<10 {
            try check(matcher.capture(node, in: view) != nil && matcher.matches() == hits, "Repeated capture")
        }
        try check(attempts == baseline, "Reused page storage unexpectedly grew")
    }

    private static func reflow() throws {
        let replay = try ReplayGrid(columns: 24, rows: 8, budget: 1_000_000)
        let grid = replay.grid
        replay.feed(Data("abcde中文xyz\r\n中文\r\nword".utf8), chunk: 1)
        let search = try index("中文")
        defer { search.close(grid) }
        try scan(search, grid, expected: 2)
        let original = grid.textView().grid.pointee.tracked_pins.count
        try check(search.navigate(-1, grid: grid) && search.selected == 1, "Select wide match")
        for cols: UInt16 in [7, 11, 24] {
            let request = GridSizeRequest(cols: cols, rows: 8, cell_width: 10, cell_height: 20, has_pixels: true)
            let result = grid.resizeSession(request)
            try check(TerminalGridResize.Status(rawValue: result.status) == .resized && !search.isCurrent(grid), "Reflow \(cols)")
            try scan(search, grid, expected: 2)
            try check(search.selected == 1 && search.paint().selected.first?.left == 5, "Tracked selection at width \(cols)")
        }
        replay.feed(Data("\u{1b}[?1049h\u{1b}[H中文".utf8))
        try check(!search.isCurrent(grid), "Screen swap invalidates the index")
        try scan(search, grid, expected: 1)
        try check(search.selected == nil && search.navigate(1, grid: grid), "New screen selection")
        replay.feed(Data("\u{1b}[?1049l".utf8))
        try scan(search, grid, expected: 2)
        try check(search.selected == 1, "Primary screen selection")
        replay.feed(Data("\u{1b}[2J".utf8))
        try scan(search, grid, expected: 0)
        try check(search.selected == nil && search.paint().selected.isEmpty &&
                  grid.textView().grid.pointee.tracked_pins.count == original, "Removed match did not release pins")
    }

    private static func history() throws {
        let replay = try ReplayGrid(columns: 120, rows: 8, budget: 8_000_000)
        let grid = replay.grid
        let lines = 1800
        replay.feed(Data(String(repeating: "key ABCabc key\r\n", count: lines).utf8))
        let screen = grid.primaryStorage!
        let history = screen.scroll.history
        let storage = history.storage
        var compression = HistoryCompression(pools: storage.pools,
            layout: storage.layout, simulate_reclaim: !storage.advise, allow_discard: nil)
        _ = scanColdHistory(history.grid, using: &compression, dimensions: screen.scroll.access.pointee.dimensions, mode: 2)
        func cold() -> Int {
            HistoryPageResidency.stats(first: history.grid.pointee.pages.first, layout: storage.layout).compressed_pages
        }
        let before = cold()
        try check(before > 1, "Expected compressed scrollback")
        let search = try index("key\nkey")
        defer { search.close(grid) }
        let first = try scan(search, grid, expected: lines - 1)
        let second = try scan(search, grid, expected: lines - 1)
        try check(before == cold() && second < first, "Search must preserve and reuse cold pages")
        try check(search.navigate(-1, grid: grid) && search.selected == lines - 2, "Navigate into history")
        try check(search.paint().selected.last?.last == true, "Publish offscreen selection")
        let stale = try index("key")
        stale.refresh(grid)
        defer { stale.close(grid) }
        replay.feed(Data("\u{1b}[3J\u{1b}[2J".utf8))
        try check(stale.capture(grid) == nil, "Cleared history invalidates pending page addresses")
        try scan(search, grid, expected: 0)
        try check(search.selected == nil && search.paint().matches.isEmpty, "History was erased")
    }

    private static func session() throws {
        let replay = try ReplayGrid(columns: 40, rows: 5)
        let channel = replay.channel
        let received = DispatchSemaphore(value: 0)
        replay.feed(Data("item item".utf8))
        let search = SessionSearch(channel: channel, redraw: {}, wake: { received.signal() })
        defer { search.stop() }
        func wait(_ total: UInt, _ selected: UInt?) throws {
            let deadline = DispatchTime.now() + 5
            while received.wait(timeout: deadline) == .success {
                if search.take() == SessionSearch.Status(total: total, selected: selected) { return }
            }
            throw ReplayError("Missing session search status \(total), \(String(describing: selected))")
        }
        let result = Array("ItEm".utf8).withUnsafeBytes { search.submit(.query, text: $0.baseAddress, count: $0.count) }
        try check(result == .performed, "Submit session search")
        try wait(2, nil)
        try check(search.submit(.next, text: nil, count: 0) == .performed, "Navigate")
        try wait(2, 0)
        let snapshot = channel.highlights.take()
        try check(snapshot?.selected.first?.left == 5 && snapshot?.matches.count == 2, "Initial highlights")
        channel.lock.search.setVisible(false)
        replay.feed(Data(" item".utf8))
        for _ in 0..<100 { channel.notifySearch() }
        try check(!channel.lock.search.pending && !channel.lock.search.consume(), "Hidden changes stay pending")
        channel.lock.search.setVisible(true)
        try wait(3, 1)
        try check(snapshot?.matches.count == 2 && channel.highlights.take()?.matches.count == 3, "Snapshot ownership")
        for _ in 0..<300 { _ = search.submit(.next, text: nil, count: 0) }
        search.stop()
        let empty = channel.highlights.take()
        try check(empty?.matches.isEmpty == true && empty?.selected.isEmpty == true &&
                  search.submit(.next, text: nil, count: 0) == .stopped, "Stop clears queued work")
    }
}
