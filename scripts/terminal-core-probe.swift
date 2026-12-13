import GhosttyKit

// Deliberately leave the host allocator, I/O and all callbacks unset.
// Any attempt to call a host service in these transactions fails the probe.
@main
struct TerminalCoreProbe {
    static func main() {
        exerciseMouse()
        precondition(TerminalGrapheme.property(of: 0x4e2d) & 3 == 2)
        precondition(TerminalGrapheme.property(of: 0x61) & 3 == 1)
        precondition(TerminalGrapheme.property(of: 0x0301) & 3 == 0)
        func joins(_ base: UInt32, _ suffix: [UInt32], _ next: UInt32) -> TerminalGrapheme.Continuation {
            suffix.withUnsafeBufferPointer { TerminalGrapheme.continuation(base: base, suffix: $0, next: next) }
        }
        precondition(joins(0x61, [], 0x0301) == .unchanged)
        precondition(joins(0x1f469, [0x200d], 0x1f4bb) == .wide)
        precondition(joins(0x1f1e8, [0x1f1f3], 0x1f1fa) == .separate)
        precondition(joins(0x0915, [0x094d], 0x0937) != .separate)
        print("PASS: native Unicode widths, combining mark, ZWJ emoji, flag pair and Indic conjunct")
        precondition(ScreenPageHeader.poolBytes == 25 * ScreenPageMemory.pageSize)
        let palette = TerminalGridResources.shared.builtIn
        precondition(palette[0] == 0x211f1d && palette[16] == 0 && palette[231] == 0xffffff && palette[255] == 0xeeeeee)
        for _ in 0..<16 { exercise() }
        exerciseSearch()
        print("PASS: independent TerminalCore, AddressSanitizer, 16 grids, 128 alternate screens, 256 resizes, 128 resets")
    }

    private static func exerciseMouse() {
        var encoder = TerminalMouseReporter()
        let size = TerminalMouseReporter.Geometry(width: 102, height: 124, left: 2, top: 4, cellWidth: 10, cellHeight: 20, columns: 10, rows: 6)
        func send(_ action: UInt8, _ x: Float, _ y: Float, pixels: Bool = false, dragging: Bool = true, mods: UInt16 = 0) -> String? {
            let event = TerminalMouseReporter.Event(tracking: MouseTracking.any.rawValue,
                format: (pixels ? MouseWireFormat.sgrPixels : .sgr).rawValue, action: action, button: 1,
                modifiers: mods, dragging: dragging, x: x, y: y)
            return encoder.packet(event, in: size).map { String(decoding: $0, as: UTF8.self) }
        }
        precondition(send(0, 12, 44, mods: 7) == "\u{1b}[<28;2;3M")
        precondition(send(2, 19, 47) == nil)
        precondition(send(2, 19, 47, pixels: true) == "\u{1b}[<32;17;43M")
        precondition(send(2, 19.5, 47, pixels: true) == "\u{1b}[<32;18;43M")
        precondition(send(2, -1, 200, dragging: false) == nil)
        precondition(send(2, -1, 200) == "\u{1b}[<32;1;6M")
        precondition(send(1, 103, 125, dragging: false) == "\u{1b}[<0;10;6m")
        precondition(send(0, .nan, 1) == nil)
        print("PASS: mouse cell coalescing, modifier mask, SGR pixels, outside drag and release")
    }

    private static func exerciseSearch() {
        let grid = TerminalGrid()!
        var defaults = SessionGridDefaults()
        defaults.cursor_style = CursorShape.block.rawValue
        let height = HistoryPageChain.standardCapacity(width: 513).rows + 2
        precondition(grid.open(size: (513, height), cell: .init(width: 9, height: 18), defaults: defaults))
        defer { grid.close() }
        let cursor = grid.primaryStorage.activeCursor
        let first = grid.textView().grid.pointee.pages.first!
        let rows = UInt16(PageDimensions(first, offset: grid.textView().pages.reader.pointee.dimensions).rows)
        precondition(rows < height)
        func write(_ scalar: UInt64, x: UInt16, y: UInt16, flags: UInt64) {
            cursor.position(x: x, y: y)
            cursor.cursor.pointee.page_cell.pointee = scalar << CellWord.contentShift
            cursor.cursor.pointee.page_row.pointee |= flags
        }
        write(65, x: 512, y: rows - 1, flags: 1 << 32)
        write(98, x: 0, y: rows, flags: 1 << 33)
        write(65, x: 1, y: rows, flags: 0)
        write(98, x: 2, y: rows, flags: 0)
        write(65, x: 3, y: rows, flags: 0)
        let links = ScreenLinkIndex()
        let host = ScreenGesture(grid: grid, view: grid.textView())
        let target = PagePosition(node: first, y: rows - 1, x: 512, garbage: false)
        let found = links.lookup(target, host: host) { subject, visit in
            guard let offset = subject.firstIndex(of: 65) else { return false }
            return visit(offset..<(offset + 3))
        }
        precondition(found?.text == "AbA" && found?.span.start.node == first && found?.span.end.node == first.pointee.next)
        let cached = links.lookup(found!.span.end, host: host) { _, _ in preconditionFailure("lost cached wrapped link") }
        precondition(cached?.text == "AbA")
        let miss = links.lookup(cursor.cursor.pointee.page_pin.pointee, host: host) { _, _ in preconditionFailure("miss rebuilt the line") }
        precondition(miss == nil)
        links.invalidate()
        precondition(links.lookup(target, host: host) { _, _ in true } == nil)
        print("PASS: wrapped link byte map across pages, cached hit and miss, invalidation")
        precondition(grid.selectAllContent() == .changed)
        precondition(grid.selectAllContent() == .unchanged)
        precondition(grid.textView().grid.pointee.tracked_pins.count == 4)
        precondition(grid.export(.selection, format: .plain)?.elementsEqual("AbAbA".utf8) == true)
        precondition(grid.export(.selection, format: .plain, descriptor: -1) == nil)
        let selected = SurfaceTextRead(view: grid.textView()).bounds(.selection)!
        let reverse = GestureRange(start: selected.end, end: selected.start, rectangle: false)
        precondition(grid.installSelection(reverse) == .changed)
        precondition(grid.export(.selection, format: .plain)?.elementsEqual("AbAbA".utf8) == true)
        precondition(grid.installSelection(nil) == .changed)
        precondition(grid.textView().grid.pointee.tracked_pins.count == 2)
        print("PASS: cross-page select-all, reverse endpoints, failed export and pin release")
        let search = Array("aBa".utf8).withUnsafeBufferPointer { TerminalSearchIndex(query: $0)! }
        func scan() {
            search.refresh(grid)
            while !search.complete { search.scan(overlap: search.capture(grid)!) }
            search.finish(grid)
        }
        scan()
        precondition(search.total == 2)
        let hits = search.paint().matches
        precondition(hits.count == 3 && hits[0].node == UInt(bitPattern: first))
        precondition(hits[0].start == rows - 1 && hits[0].end == rows && !hits[0].last)
        precondition(hits[1].start == 0 && hits[1].end == 1 && hits[1].last)
        precondition(hits[1].left == 512 && hits[1].right == 1 && hits[2].left == 1 && hits[2].right == 3)
        precondition(search.navigate(-1, grid: grid) && search.selected == 1 && search.paint().selected.count == 2)
        scan()
        precondition(search.selected == 1)
        precondition(search.navigate(1, grid: grid) && search.selected == 0)
        TerminalGrid.reset(grid.state, lifetime: grid.lifetime)
        scan()
        precondition(search.total == 0 && search.selected == nil && search.paint().matches.isEmpty)
        search.close(grid)
        precondition(grid.textView().grid.pointee.tracked_pins.count == 2)
        print("PASS: native overlapping search across soft-wrapped pages, selection, reset and pin release")
    }

    private static func exercise() {
        let terminal = TerminalGrid()!
        var defaults = SessionGridDefaults()
        defaults.cursor_style = CursorShape.block.rawValue
        defaults.image_budget = 1 << 20
        defaults.grapheme_clusters = true
        precondition(terminal.open(size: (80, 24), cell: .init(width: 9, height: 18), defaults: defaults))
        defer { terminal.close() }
        let primary = terminal.screens.pointee.primary
        let cursor = terminal.primaryStorage.activeCursor
        for _ in 0..<8 {
            cursor.position(x: 11, y: 3)
            let original = cursor.pin.node
            precondition(cursor.adjustPage(.styles, at: cursor.pin) == .success)
            precondition(cursor.pin.node != original)
            precondition(cursor.cursor.pointee.x == 11 && cursor.cursor.pointee.y == 3)
            let key = Array("https://example.org/历史".utf8)
            key.withUnsafeBufferPointer { bytes in
                let input = PageHyperlinkInput(uri: bytes.baseAddress, uri_length: bytes.count,
                                               explicit_id: bytes.baseAddress, id_length: 5, implicit_id: 0)
                precondition(cursor.beginLink(input) == .success)
            }
            precondition(cursor.cursor.pointee.hyperlink != nil)
            precondition(terminal.switchScreen(.altScreenSaveCursorClearEnter, enabled: true) {} == 0)
            precondition(terminal.screens.pointee.active != primary && cursor.cursor.pointee.hyperlink == nil)
            precondition(terminal.activeStorage.scroll.no_history)
            for width: UInt16 in [513, 80] {
                let size = GridSizeRequest(cols: width, rows: 24, cell_width: 9, cell_height: 18, has_pixels: true)
                let result = terminal.resize(size, reportReflow: { _ in preconditionFailure() },
                                             reportReplacement: { _ in preconditionFailure() })
                precondition(result.status == TerminalGridResize.Status.resized.rawValue)
                precondition(terminal.activeStorage.scroll.history.grid.pointee.cols == width)
                precondition(terminal.primaryStorage.scroll.history.grid.pointee.cols == width)
            }
            precondition(terminal.switchScreen(.altScreenSaveCursorClearEnter, enabled: false) {} == 0)
            precondition(terminal.screens.pointee.active == primary)
            TerminalGrid.reset(terminal.state, lifetime: terminal.lifetime)
            precondition(terminal.alternateFields == nil)
            precondition(cursor.cursor.pointee.x == 0 && cursor.cursor.pointee.y == 0)
            precondition(terminal.primaryStorage.scroll.history.grid.pointee.tracked_pins.count == 2)
        }
    }
}
