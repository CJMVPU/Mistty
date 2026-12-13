import Foundation
import GhosttyKit

struct ResizeBenchmark {
    static func fill(_ terminal: ReplayGrid, lines: Int, width: Int) {
        var random = CorpusRandom(seed: 0xb3)
        let lower = max(1, width / 4)
        let upper = width * 5 / 2
        var line = Data()
        for row in 0..<lines {
            line.removeAll(keepingCapacity: true)
            if row % 64 == 0 { line.append(contentsOf: "\u{1b}[48;2;20;40;60m".utf8) }
            if row % 64 == 32 { line.append(contentsOf: "\u{1b}[m".utf8) }
            if row % 16 != 15 {
                let length = lower + Int(random.below(UInt64(upper - lower)))
                var index = 0
                while index < length {
                    if row % 8 == 7 && index % 16 == 8 && index + 3 <= length {
                        line.append(contentsOf: "漢".utf8)
                        index += 3
                    } else {
                        line.append(index % 8 == 7 ? 32 : 97 + random.below(UInt8(26)))
                        index += 1
                    }
                }
            }
            line.append(contentsOf: [13, 10])
            terminal.feed(line)
        }
    }

    private struct Sample {
        let duration: UInt64
        let compressed: Int
        let raw: Int
        let before: Int
        let after: Int
    }

    static func memory(_ grid: TerminalGrid, compress: Bool, incremental: Bool = false) -> HistoryMemoryStats {
        let screen = grid.primaryStorage!
        let history = screen.scroll.history
        let storage = history.storage
        if compress {
            var context = HistoryCompression(pools: storage.pools,
                allocator: screen.page_allocator.assumingMemoryBound(to: HistoryBlockAllocator.self).pointee,
                layout: storage.layout, simulate_reclaim: !storage.advise, allow_discard: nil)
            _ = scanColdHistory(history.grid, using: &context, dimensions: screen.scroll.access.pointee.dimensions, mode: incremental ? 1 : 2)
        }
        let stats = HistoryPageResidency.stats(first: history.grid.pointee.pages.first, layout: storage.layout)
        return stats
    }

    static func run(_ options: Arguments) throws {
        try options.validate(["terminal-cols", "terminal-rows", "loops", "mode", "report", "cold", "resize-cols",
                              "resize-rows", "fill-lines", "scrollback-bytes"])
        let mode = try options.value("mode", "cols", allowed: ["noop", "cols", "cols-no-reflow", "rows", "both"])
        let cols = try options.number("terminal-cols", UInt16(120))
        let rows = try options.number("terminal-rows", UInt16(80))
        let width = try options.number("resize-cols", max(1, cols / 2))
        let height = try options.number("resize-rows", max(1, rows / 2))
        let cold = try options.flag("cold")
        let report = try options.flag("report")
        if (cold || report) && ["rows", "noop"].contains(mode) { throw ReplayError("Use a column mode for measurements") }
        let loops = try options.number("loops", UInt32(1))
        let cycles = Int(loops) * (["noop": 50_000_000, "cols-no-reflow": 1500, "rows": 2_500_000][mode] ?? 25)
        let replay = try ReplayGrid(columns: cols, rows: rows, budget: options.number("scrollback-bytes", 50_000_000, minimum: 0))
        try fill(replay, lines: options.number("fill-lines", 10000, minimum: 0), width: Int(cols))
        try replay.feed(options.data())
        let grid = replay.grid
        if mode == "cols-no-reflow" { grid.modes.pointee.set(.wraparound, enabled: false) }
        let newCols = mode == "rows" ? cols : width
        let newRows = mode == "rows" || mode == "both" ? height : rows
        func resize(_ columns: UInt16, _ rows: UInt16) throws {
            let request = GridSizeRequest(cols: columns, rows: rows, cell_width: 10, cell_height: 20, has_pixels: true)
            let result = grid.resizeSession(request)
            switch TerminalGridResize.Status(rawValue: result.status) {
            case .unchanged, .resized: break
            default: throw ReplayError("Resize failed for \(columns)x\(rows)")
            }
        }
        var samples: [Sample] = []
        var before = HistoryMemoryStats()
        func rowCount() -> Int { grid.primaryStorage.scroll.history.grid.pointee.total_rows }
        let interval = ReplayInterval(options.action)
        defer { interval.end() }
        for cycle in 0..<cycles {
            if !report && !cold {
                if mode != "noop" { try resize(newCols, newRows) }
                try resize(cols, rows)
                continue
            }
            let stats = memory(grid, compress: cold)
            if cold && stats.compressed_pages == 0 { throw ReplayError("Cold resize requires compressible history") }
            if cycle == 0 { before = stats }
            let rowsBefore = rowCount()
            let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            try resize(newCols, newRows)
            try resize(cols, rows)
            let duration = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start
            if report {
                samples.append(.init(duration: duration, compressed: stats.compressed_pages, raw: stats.raw_bytes,
                                     before: rowsBefore, after: rowCount()))
            }
        }
        guard report else { return }
        let after = memory(grid, compress: false)
        print("terminal-resize mode=\(mode) cold=\(cold) cycles=\(samples.count)")
        for (index, sample) in samples.enumerated() {
            print("terminal-resize cycle=\(index) resize_ns=\(sample.duration) compressed_pages=\(sample.compressed) " +
                  "raw_bytes_before=\(sample.raw) rows_before=\(sample.before) rows_after=\(sample.after)")
        }
        for (stage, stats) in [("before", before), ("after", after)] {
            print("terminal-resize memory=\(stage) resident_pages=\(stats.resident_pages) compressed_pages=\(stats.compressed_pages) " +
                  "raw_bytes=\(stats.raw_bytes) encoded_bytes=\(stats.encoded_bytes) " +
                  "estimated_page_backing_bytes=\(stats.resident_backing_bytes + stats.encoded_bytes)")
        }
    }
}
