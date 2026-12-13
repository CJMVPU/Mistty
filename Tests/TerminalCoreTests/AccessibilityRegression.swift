import Foundation

enum AccessibilityRegression {
    private struct Corpus: Decodable {
        let input: String
        let ranges: [[Int]]
    }

    private static func cell(_ grid: TerminalGrid, _ x: UInt16, _ y: Int) throws -> PagePosition {
        let view = grid.textView()
        var pin = PagePosition(node: view.grid.pointee.pages.first, y: 0, x: 0, garbage: false)
        guard pin.moveRows(UInt(y), dimensions: view.pages.reader.pointee.dimensions, forward: true) == 0 else {
            throw ReplayError("No cell at \(x),\(y)")
        }
        pin.x = x
        return pin
    }

    private static func snapshot(_ cache: SurfaceAccessibility, _ grid: TerminalGrid) throws -> SurfaceAccessibility.Snapshot {
        cache.update(SurfaceTextRead(view: grid.textView()))
        guard let result = cache.snapshot else { throw ReplayError("No accessibility snapshot") }
        return result
    }

    static func run(_ directory: URL) throws {
        let data = try Data(contentsOf: directory.appendingPathComponent("accessibility.json"))
        let cases = try JSONDecoder().decode([Corpus].self, from: data)
        try check(cases.count == 6, "Missing accessibility corpus")
        for item in cases {
            try compare(item)
        }
        try graphemes()
        try history()
        try revisions()
        print("Checked 1,152 UTF-16 viewport and selection ranges")
    }

    // Each legacy snapshot stores the visible location and length, followed
    // by pairs for each disjoint segment in a rectangular selection.
    private static func compare(_ item: Corpus) throws {
        let replay = try ReplayGrid(columns: 4, rows: 3, budget: 1_048_576)
        let grid = replay.grid
        replay.feed(Data(item.input.replacingOccurrences(of: "\n", with: "\r\n").utf8))
        let cache = SurfaceAccessibility()
        let initial = try snapshot(cache, grid)
        let export = SurfaceTextRead(view: grid.textView()).snapshot(.screen)
        try check(export?.text.utf8.elementsEqual(initial.text.utf8) == true, "Formatter differs for \(item.input)")
        let last = grid.textView().grid.pointee.total_rows - 1
        try check(item.ranges.count == 192, "Incomplete accessible range fixture")
        var index = 0
        for rectangle in [false, true] {
            for y in [0, last / 2, last] {
                for x: UInt16 in 0..<4 {
                    let a = try cell(grid, x, y)
                    for column: UInt16 in 0..<4 {
                        let b = try cell(grid, column, last)
                        let installed = grid.installSelection(.init(start: b, end: a, rectangle: rectangle))
                        try check(installed != .failed, "Could not track selection")
                        for edge: ScreenViewport.Action in [.active, .top] {
                            grid.textView().navigateViewport(edge, 0)
                            let result = try snapshot(cache, grid)
                            let actual = ([result.visibleRange] + result.selectedRanges).flatMap { [$0.location, $0.length] }
                            try check(result.textRevision == initial.textRevision && result.cocoaText === initial.cocoaText,
                                      "Range-only update replaced the document")
                            try check(item.ranges[index] == actual,
                                      "\(item.input.prefix(16)) #\(index) expected \(item.ranges[index]) got \(actual)")
                            index += 1
                        }
                    }
                }
            }
        }
    }

    private static func graphemes() throws {
        let replay = try ReplayGrid(columns: 8, rows: 2)
        let grid = replay.grid
        replay.feed(Data("a中🙂e\u{301}z".utf8), chunk: 1)
        let cache = SurfaceAccessibility()
        for (x, expected) in [(0, 1), (1, 1), (1, 1), (2, 2), (2, 2), (4, 2), (6, 1)].enumerated() {
            let pin = try cell(grid, UInt16(x), 0)
            _ = grid.installSelection(.init(start: pin, end: pin, rectangle: false))
            let result = try snapshot(cache, grid)
            try check(result.selectedRanges == [NSRange(location: expected.0, length: expected.1)], "Grapheme at \(x)")
        }
        let wrapped = try ReplayGrid(columns: 4, rows: 3)
        wrapped.feed(Data("abc🙂e\u{301}z".utf8))
        for (x, y): (UInt16, Int) in [(3, 0), (0, 1), (1, 1)] {
            let pin = try cell(wrapped.grid, x, y)
            _ = wrapped.grid.installSelection(.init(start: pin, end: pin, rectangle: false))
            let value = try snapshot(cache, wrapped.grid)
            try check(value.text == "abc🙂e\u{301}z" && value.selectedRanges == [NSRange(location: 3, length: 2)],
                      "Wide spacer at \(x),\(y)")
        }
    }

    private static func history() throws {
        let replay = try ReplayGrid(columns: 8, rows: 2, budget: 1_048_576)
        let grid = replay.grid
        let cache = SurfaceAccessibility()
        let empty = try snapshot(cache, grid)
        try check(empty.text.isEmpty && empty.visibleRange == NSRange(location: 0, length: 0), "Empty screen")
        replay.feed(Data("old\r\n😀Z\r\nend".utf8))
        let start = try cell(grid, 1, 0)
        let end = try cell(grid, 2, 1)
        _ = grid.installSelection(.init(start: start, end: end, rectangle: false))
        let bottom = try snapshot(cache, grid)
        try check(bottom.text == "old\n😀Z\nend" && bottom.visibleRange == NSRange(location: 4, length: 7) &&
                  bottom.selectedRanges == [NSRange(location: 1, length: 6)], "Offscreen selection")
        grid.textView().navigateViewport(.top, 0)
        let top = try snapshot(cache, grid)
        try check(top.visibleRange == NSRange(location: 0, length: 7) && top.textRevision == bottom.textRevision,
                  "Viewport changed accessible text")
    }

    private static func revisions() throws {
        let replay = try ReplayGrid(columns: 32, rows: 4, budget: 2_000_000)
        let cache = SurfaceAccessibility()
        let grid = replay.grid
        replay.feed(Data(String(repeating: "abc中文\r\n", count: 2000).utf8))
        let before = try snapshot(cache, grid)
        try check(before.text.hasPrefix("abc中文\n") && before.cocoaText.length == 11_999, "History length")
        // The debounced startup resize can arrive after the first snapshot.
        let pixels = GridSizeRequest(cols: 32, rows: 4, cell_width: 10, cell_height: 20, has_pixels: true)
        let result = grid.resizeSession(pixels)
        try check(result.status == TerminalGridResize.Status.unchanged.rawValue &&
                  grid.geometry.pointee.width_px == 320 && grid.geometry.pointee.height_px == 80,
                  "Pixel-only resize did not update geometry")
        let unchanged = try snapshot(cache, grid)
        try check(unchanged.textRevision == before.textRevision && unchanged.cocoaText === before.cocoaText,
                  "Pixel-only resize recaptured the accessibility document")
        for _ in 0..<100 {
            let same = try snapshot(cache, grid)
            try check(same.revision == before.revision && same.cocoaText === before.cocoaText, "Unchanged history recaptured")
        }
        replay.feed(Data("\u{1b}[?1049h\u{1b}[Halt".utf8))
        let alternate = try snapshot(cache, grid)
        try check(alternate.text == "alt" && alternate.textRevision != before.textRevision, "Alternate screen")
        replay.feed(Data("\u{1b}[?1049l\u{1b}[3J".utf8))
        let pruned = try snapshot(cache, grid)
        try check(pruned.text != alternate.text && pruned.text.count < before.text.count, "Pruned history")
    }
}
