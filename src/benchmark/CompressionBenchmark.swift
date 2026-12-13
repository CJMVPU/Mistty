import Foundation
import GhosttyKit

enum CompressionBenchmark {
    private static func percentage(_ count: Int, _ total: Int) -> String {
        String(format: "%.2f%%", total == 0 ? 0 : Double(count) * 100 / Double(total))
    }

    static func scrollback(_ options: Arguments) throws {
        try options.validate(["mode", "terminal-cols", "terminal-rows", "max-scrollback"])
        let mode = try options.value("mode", "compress", allowed: ["noop", "compress", "incremental", "restore", "report"])
        let replay = try ReplayGrid(columns: options.number("terminal-cols", 120), rows: options.number("terminal-rows", 80),
                                    budget: options.number("max-scrollback", 10_000_000, minimum: 0))
        try replay.feed(options.data(), chunk: 65536)
        if mode == "noop" { return }
        let grid = replay.grid
        // History always belongs to the primary screen even when the last VT
        // sequence entered the alternate screen.
        let interval = ReplayInterval(options.action)
        defer { interval.end() }
        let stats = ResizeBenchmark.memory(grid, compress: true, incremental: mode == "incremental")
        if mode == "restore" {
            let screen = grid.primaryStorage!
            let pages = screen.scroll.history.grid.pointee
            let reader = screen.scroll.access.pointee
            guard let active = PagePosition.locate(edge: pages.pages.last!, distance: UInt(pages.rows),
                                                    fromEnd: true, dimensions: reader.dimensions) else {
                throw ReplayError("Missing active screen")
            }
            var node = pages.pages.first
            let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            while let current = node, current != active.node {
                _ = reader.page(current)
                node = current.pointee.next
            }
            let elapsed = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start
            let after = ResizeBenchmark.memory(grid, compress: false)
            guard after.compressed_pages == 0 else { throw ReplayError("Cold pages remain after restore") }
            print("scrollback-restore restored=\(stats.compressed_pages) restore_ns=\(elapsed)")
        } else {
            let raw = stats.decommitted_raw_bytes
            let encoded = stats.encoded_bytes
            print("scrollback-compression compressed=\(stats.compressed_pages) raw=\(raw) encoded=\(encoded) " +
                  "ratio=\(percentage(encoded, raw)) savings=\(raw - encoded)")
        }
    }

    static func pages(_ options: Arguments) throws {
        try options.validate(["mode", "loops", "page-size", "retained-pages"])
        let mode = try options.value("mode", "compress", allowed: ["noop", "compress", "store", "decompress", "report"])
        let loops = try options.number("loops", UInt32(1))
        let size = try options.number("page-size", 400 * 1024)
        let retained = try options.number("retained-pages", 25)
        let data = try options.data(limit: 64 * 1024 * 1024)
        if data.isEmpty || mode == "noop" { return }
        let largest = min(size, data.count)
        let bound = largest + largest / 255 + 16
        let workspace = UnsafeMutableRawPointer.allocate(byteCount: historyLZ4WorkspaceSize(), alignment: 16)
        let output = UnsafeMutableRawPointer.allocate(byteCount: bound, alignment: 16)
        defer { workspace.deallocate(); output.deallocate() }
        var total = 0
        var stored = [Data]()
        var next = 0
        let interval = ReplayInterval(options.action)
        defer { interval.end() }
        try data.withUnsafeBytes { raw in
            let start = raw.baseAddress!
            for _ in 0..<(mode == "report" || mode == "decompress" ? 1 : loops) {
                for (index, offset) in stride(from: 0, to: data.count, by: largest).enumerated() {
                    let count = min(size, data.count - offset)
                    let capacity = mode == "store" ? HistoryPageResidency.scratchBytes(for: count) : bound
                    if capacity == 0 { continue }
                    let bytes = encodeHistoryLZ4(start + offset, count, output, capacity, workspace)
                    if mode == "store" && bytes == 0 { continue }
                    guard bytes != 0 else { throw ReplayError("LZ4 failed on page \(index)") }
                    total += bytes
                    switch mode {
                    case "report":
                        print("page-compression page=\(index) raw=\(count) encoded=\(bytes) ratio=\(percentage(bytes, count))")
                    case "store", "decompress":
                        let copy = Data(bytes: output, count: bytes)
                        if mode == "decompress" || stored.count < retained { stored.append(copy) } else { stored[next] = copy }
                        next = (next + 1) % retained
                    default: break
                    }
                }
            }
            if mode == "decompress" {
                func decode(check: Bool) throws {
                    for (index, block) in stored.enumerated() {
                        let offset = index * largest
                        let count = min(largest, data.count - offset)
                        let status = block.withUnsafeBytes { decodeHistoryLZ4($0.baseAddress, $0.count, output, count) }
                        guard status == 0, !check || memcmp(start + offset, output, count) == 0 else {
                            throw ReplayError("Page \(index) failed LZ4 roundtrip")
                        }
                    }
                }
                try decode(check: true)
                let begin = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                for _ in 0..<loops { try decode(check: false) }
                print("page-decompression decode_ns=\(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - begin) blocks=\(stored.count)")
            }
        }
        if mode == "report" {
            print("page-compression total pages=\((data.count - 1) / largest + 1) raw=\(data.count) encoded=\(total) " +
                  "ratio=\(percentage(total, data.count)) workspace=\(historyLZ4WorkspaceSize()) output_bound=\(bound)")
        } else if mode == "store" {
            print("page-storage retained=\(stored.count) retained_bytes=\(stored.reduce(0) { $0 + $1.count })")
        }
    }
}
