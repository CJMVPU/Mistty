import Foundation
import GhosttyKit

/// Same viewport, dirty flags, row sharing and image capture as the native
/// renderer. No drawable or display link is needed for a headless replay.
struct ScreenBenchmark {
    private let replay: ReplayGrid
    private let mode: String
    private let count: Int

    init(_ args: Arguments) throws {
        try args.validate(["mode", "loops", "iterations", "terminal-cols", "terminal-rows", "scrollback-bytes"])
        let modes = ["noop", "clone", "render", "render-locked", "render-clean", "render-partial",
                     "accessibility", "accessibility-reuse", "links", "links-cached",
                     "hold-fresh", "hold-reuse", "hold-incremental", "hold-partial", "hold-partial-full"]
        mode = try args.value("mode", "clone", allowed: modes)
        let base = switch mode {
        case "noop", "clone": 1000
        case "render", "render-locked": 50_000
        case "render-clean": 3_000_000
        case "render-partial": 2_000_000
        case "accessibility", "accessibility-reuse": 100
        default: 2000
        }
        let loops = try args.number("loops", UInt32(1))
        count = try args.number("iterations", base * Int(loops))
        let rows = try args.number("terminal-rows", UInt16(80))
        let budget = try args.number("scrollback-bytes", ReplayGrid.defaultHistoryBytes, minimum: 0)
        replay = try ReplayGrid(columns: args.number("terminal-cols", 120), rows: rows,
                                budget: budget, images: true)
        replay.feed(Data(("\u{1b}[48;2;20;40;60m" + String(repeating: "hello\r\n", count: Int(rows) - 1) + "hello").utf8))
        replay.feed(try args.data())
    }

    func run() throws {
        switch mode {
        case "noop", "clone": try clone()
        case "accessibility", "accessibility-reuse": accessibility()
        case "links", "links-cached": try links()
        default: try render()
        }
    }

    private func report(_ start: UInt64, _ result: String) {
        let elapsed = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start
        print("mode=\(mode) elapsed_ns=\(elapsed) \(result)")
    }

    private func capture(previous: TerminalViewportFrame?) -> TerminalViewportFrame {
        let read = SurfaceTextRead(view: replay.grid.textView())
        return TerminalViewportFrame(grid: replay.grid, read: read, identity: .init(read), mouse: .init(), previous: previous)
    }

    @inline(never) private func screenCursor(_ record: ScreenResources) -> UInt16 {
        record.record.pointee.cursor.x
    }

    private func clone() throws {
        let read = SurfaceTextRead(view: replay.grid.textView())
        let reader = read.view.pages.reader.pointee
        var pin = read.viewport
        var pages = [UnsafeMutablePointer<PhysicalPageHeader>]()
        for row in 0..<read.view.grid.pointee.rows {
            if row > 0 { precondition(pin.moveRows(1, dimensions: reader.dimensions, forward: true) == 0) }
            let page = reader.page(pin.node!)
            if pages.last != page { pages.append(page) }
        }
        var bytes = 0, cursor = 0
        let interval = ReplayInterval(mode)
        defer { interval.end() }
        let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        for _ in 0..<count {
            if mode == "noop" {
                cursor &+= Int(screenCursor(replay.grid.activeStorage))
                continue
            }
            for page in pages {
                var copy = PhysicalPageHeader()
                guard ScreenPageHeader.clone(page, to: &copy, borrowing: nil) == 0 else { throw ReplayError("Page clone failed") }
                bytes &+= copy.memory.length
                ScreenPageHeader.destroy(&copy)
            }
        }
        report(start, "iterations=\(count) pages=\(pages.count) copied_bytes=\(bytes) cursor_sum=\(cursor)")
    }

    private func accessibility() {
        let read = SurfaceTextRead(view: replay.grid.textView())
        var cache = SurfaceAccessibility(), captures = 0
        let interval = ReplayInterval(mode)
        defer { interval.end() }
        let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        for _ in 0..<count {
            if mode == "accessibility" { cache = SurfaceAccessibility() }
            let before = cache.snapshot?.textRevision
            cache.update(read)
            if before != cache.snapshot?.textRevision { captures += 1 }
        }
        report(start, "captures=\(captures) bytes=\(cache.snapshot?.text.utf8.count ?? 0)")
    }

    private func links() throws {
        let frame = capture(previous: nil)
        guard let pattern = PointerPattern(#"https?://[^\s]+"#) else { throw ReplayError("Invalid URL expression") }
        let cached = mode == "links-cached"
        var matches = [[UInt64]](), highlighted = 0
        let interval = ReplayInterval(mode)
        defer { interval.end() }
        let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        for index in 0..<count {
            let point = UInt64(index % Int(frame.identity.columns))
            if !cached || index == 0 {
                matches.removeAll(keepingCapacity: true)
                frame.scanLinks(pattern) { cells in
                    guard cached || cells.contains(point) else { return true }
                    var match = [UInt64]()
                    for cell in cells where match.last != cell { match.append(cell) }
                    matches.append(match)
                    return cached
                }
            }
            highlighted &+= matches.first { $0.contains(point) }?.count ?? 0
        }
        report(start, "rebuilds=\(cached ? 1 : 0) highlighted_cells=\(highlighted)")
    }

    private func render() throws {
        let grid = replay.grid
        let read = SurfaceTextRead(view: grid.textView())
        let reader = read.view.pages.reader.pointee
        var middle = read.viewport
        precondition(middle.moveRows(UInt(read.view.grid.pointee.rows / 2), dimensions: reader.dimensions, forward: true) == 0)
        let header = UnsafeMutablePointer(mutating: reader.page(middle.node!).pointee.rowHeaders) + Int(middle.y)
        let partial = mode == "hold-partial" || mode == "hold-partial-full"
        let change = Data("\u{1b}[Hx".utf8)
        let redraw = ["render", "render-locked", "hold-fresh", "hold-reuse", "hold-partial-full"].contains(mode)
        let hold = mode.hasPrefix("hold-")
        let cell = KittyExtent(width: 10, height: 20)
        let images = TerminalImagePlane()
        images.rebuild(grid, cell: cell, capture: true)
        guard let initial = images.snapshot() else { throw ReplayError("Image snapshot failed") }
        defer { withExtendedLifetime(initial) {} }
        let slots = initial.slots
        var bytes = 0
        for index in 0..<slots.capacity where slots.occupied[index] == 0x80 {
            let pixels = slots.entries[index].image.pending
            bytes += Int(pixels.width) * Int(pixels.height) * 4
        }
        var frame = capture(previous: nil)
        var checksum: UInt64 = 0, copied = 0
        let interval = ReplayInterval(mode)
        defer { interval.end() }
        let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        for _ in 0..<count {
            if partial { replay.feed(change) }
            if redraw { grid.state.pointee.flags |= TerminalGridFlags.clear }
            if mode == "render-partial" { header.pointee |= EraseRowFlag.dirty }
            let next = mode == "render-locked" ? replay.channel.read { capture(previous: frame) } :
                capture(previous: mode == "hold-fresh" ? nil : frame)
            if hold {
                images.rebuild(grid, cell: cell, capture: true)
                guard images.snapshot() != nil else { throw ReplayError("Image snapshot failed") }
            }
            for index in next.rows.indices where frame.rows[index] !== next.rows[index] { copied += 1 }
            checksum &+= (next.rows[0].text.cells[0] >> CellWord.contentShift) & 0x1fffff
            frame = next
        }
        report(start, "checksum=\(checksum) captures=\(count) images=\(slots.count) pixel_bytes=\(bytes) copied_rows=\(copied)")
    }
}
