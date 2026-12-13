import Foundation

enum LinkRegression {
    private struct Example: Decodable {
        let input: String
        let expected: String?
    }

    private static func matches(_ pattern: PointerPattern, _ input: String) throws -> [String] {
        var results = [String]()
        let complete = Array(input.utf8).withUnsafeBufferPointer { bytes in
            pattern.scan(bytes) { range in
                results.append(String(decoding: bytes[range], as: UTF8.self))
                return true
            }
        }
        try check(complete, "Invalid link subject \(input)")
        return results
    }

    static func run(_ directory: URL) throws {
        guard let pattern = PointerPattern(), let empty = PointerPattern("a*"),
              let limited = PointerPattern("(*NO_START_OPT)(*NO_AUTO_POSSESS)^(a+)+$") else {
            throw ReplayError("PCRE2 compilation failed")
        }
        let data = try Data(contentsOf: directory.appendingPathComponent("links.json"))
        let examples = try JSONDecoder().decode([Example].self, from: data)
        try check(examples.count == 95, "Missing URL and path cases")
        for item in examples {
            let first = try matches(pattern, item.input).first
            try check(first?.utf8.elementsEqual(item.expected?.utf8 ?? "".utf8) ?? (item.expected == nil),
                      "Link match \(item.input) got \(first ?? "<none>") expected \(item.expected ?? "<none>")")
        }
        let longName = try matches(pattern, "$" + String(repeating: "1", count: 1024) + "/file.txt")
        try check(longName.isEmpty && PointerPattern("(") == nil, "Invalid path or pattern")
        let invalid = [UInt8(0xff)].withUnsafeBufferPointer { empty.scan($0) { _ in true } }
        try check(!invalid, "Invalid UTF-8")
        for (sample, expected) in [("", []), ("bbb", []), ("baa", ["aa"])] {
            let ranges = try matches(empty, sample)
            try check(ranges == expected, "Empty matches must not stall")
        }
        for _ in 0..<3 {
            let exhausted = try matches(limited, String(repeating: "a", count: 30) + "!")
            let retry = try matches(limited, "aaa")
            try check(exhausted.isEmpty && retry == ["aaa"], "Backtracking budget and matcher reuse")
        }
        try grid(pattern)
        try bounds()
        print("Checked \(examples.count + 1) link cases and live viewport positions")
    }

    private static func grid(_ pattern: PointerPattern) throws {
        let replay = try ReplayGrid(columns: 12, rows: 6, budget: 2_000_000)
        let grid = replay.grid
        let url = "https://example.com/中文"
        replay.feed(Data(("A " + url + " ./cafe\u{301}.txt").utf8), chunk: 1)
        let cache = ScreenLinkIndex()
        var scans = 0
        func hit(_ x: UInt16, _ y: UInt16) -> ScreenLink? {
            var view = grid.textView()
            view.mouse_x = x
            view.mouse_y = y
            let host = ScreenGesture(grid: grid, view: view)
            guard let pin = host.hit else { return nil }
            return cache.lookup(pin, host: host) { bytes, visit in
                scans += 1
                return pattern.scan(bytes, visit: visit)
            }
        }
        try check(hit(2, 0)?.text == url && hit(0, 1)?.text == url && hit(1, 0) == nil && scans == 1, "Wrapped hit and miss")
        let path = hit(6, 2)
        try check(path?.text == "./cafe\u{301}.txt" && scans == 1, "Combining path hit")
        let read = SurfaceTextRead(view: grid.textView())
        let frame = TerminalViewportFrame(grid: grid, read: read, identity: .init(read), mouse: .init(), previous: nil)
        var ranges = [[UInt64]]()
        frame.scanLinks(pattern) { ranges.append(Array($0)); return true }
        try check(ranges.count == 2 && ranges[0].count == url.utf8.count && ranges[0].first == 2 &&
                  ranges[0].last == 2 << 32 && ranges[1].count == "./cafe\u{301}.txt".utf8.count, "Rendered byte map \(ranges)")
        if let path {
            try check(grid.installSelection(path.span) == .changed && hit(6, 2)?.text == path.text && scans == 1,
                      "Selection alone must not invalidate content")
            _ = grid.installSelection(nil)
        }
        replay.feed(Data("\u{1b}[?1049h\u{1b}[Hplain".utf8))
        try check(hit(2, 0) == nil && scans == 2, "Alternate screen invalidation")
        replay.feed(Data("\u{1b}[?1049l".utf8))
        try check(hit(2, 0)?.text == url && scans == 3, "Primary screen restored")
        replay.feed(Data("\u{1b}[H\u{1b}[2J\u{1b}]8;id=x;https://example.org\u{7}label\u{1b}]8;;\u{7}".utf8))
        let host = ScreenGesture(grid: grid, view: grid.textView())
        guard let pin = host.hit else { throw ReplayError("No visible cell") }
        let explicit = ScreenLink.explicit(at: pin, in: host.view)
        try check(explicit?.osc8 == true && explicit?.text == "https://example.org" && hit(2, 0) == nil, "OSC 8 label")
    }

    private static func bounds() throws {
        let replay = try ReplayGrid(columns: 1100, rows: 2)
        replay.feed(Data(String(repeating: "x", count: 1100).utf8))
        let host = ScreenGesture(grid: replay.grid, view: replay.grid.textView())
        guard var pin = host.hit else { throw ReplayError("No visible cell") }
        let index = ScreenLinkIndex()
        pin.x = 1080
        var scans = 0
        for _ in 0..<2 {
            let link = index.lookup(pin, host: host) { bytes, visit in
                scans += 1
                for offset in bytes.indices where !visit(offset..<(offset + 1)) { break }
                return true
            }
            try check(link?.span.start.x == 1080, "Link beyond retention limit")
        }
        try check(scans == 2, "Partial result set must not be cached")
        let missing = index.lookup(pin, host: host) { _, _ in false }
        let retry = index.lookup(pin, host: host) { _, visit in visit(0..<1100) }
        try check(missing == nil && retry?.text.count == 1100, "Retry incomplete scan")
    }
}
