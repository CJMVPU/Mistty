import Foundation
import GhosttyKit

final class FormatterBenchmark {
    private var output = Data()
    private var positions = ExportPositionMap()
    deinit { positions.release() }

    func format(_ grid: TerminalGrid, region: String, emit: String, unwrap: Bool, pins: Bool) throws {
        output.removeAll(keepingCapacity: true)
        positions.count = 0
        positions.runCount = 0
        let view = grid.textView()
        let storage = view.grid.pointee
        let dimensions = view.pages.reader.pointee.dimensions
        guard var bounds = SurfaceTextRead(view: view).bounds(.screen) else { throw ReplayError("Missing grid") }
        if region == "history" {
            guard storage.total_rows > Int(storage.rows) else { return }
            guard let last = PagePosition.locate(edge: storage.pages.last!, distance: UInt(storage.rows) + 1,
                                                 fromEnd: true, dimensions: dimensions) else { throw ReplayError("No history end") }
            bounds.end = last
            bounds.end.x = UInt16(PageDimensions(last.node!, offset: dimensions).columns - 1)
        } else if region == "active" {
            guard let first = PagePosition.locate(edge: storage.pages.last!, distance: UInt(storage.rows),
                                                  fromEnd: true, dimensions: dimensions) else { throw ReplayError("No active screen") }
            bounds.start = first
        }
        let options = PageTextOptions(columns: 0, rows: 0, unwrap: unwrap, trackPoints: pins)
        var sink = ExportSink()
        sink.format = emit == "plain" ? 0 : emit == "vt" ? 1 : 2
        sink.foreground = 0x1000000
        sink.background = 0x1000000
        sink.context = Unmanaged.passUnretained(self).toOpaque()
        sink.write = { raw, bytes, _, count in
            Unmanaged<FormatterBenchmark>.fromOpaque(raw!).takeUnretainedValue().output.append(bytes!, count: count)
            return true
        }
        let written = withUnsafeMutablePointer(to: &positions) { map in
            sink.map = pins ? map : nil
            return view.pages.format(from: bounds.start, through: bounds.end, options: options, to: sink)
        }
        guard written, !pins || output.count == positions.count else { throw ReplayError("Formatter or pin map failed") }
    }

    private func report(_ grid: TerminalGrid, emit: String, region: String, pins: Bool) {
        let storage = grid.textView().grid.pointee
        var coordinates = [UInt32]()
        coordinates.reserveCapacity(positions.count)
        for index in 0..<positions.count {
            let word = positions.points![index]
            coordinates.append(UInt32(word & 0xffff) | UInt32(truncatingIfNeeded: word >> 32) << 16)
        }
        var node = storage.pages.first
        var pages = 0
        while let current = node {
            pages += 1
            node = current.pointee.next
        }
        let rows = storage.total_rows
        print("terminal-formatter emit=\(emit) region=\(region) pages=\(pages) rows=\(rows) cols=\(storage.cols) " +
              "cells=\(rows * Int(storage.cols)) out_bytes=\(output.count) pin_bytes=\(positions.count) " +
              "out_hash=\(output.withUnsafeBytes(wyhash)) pin_hash=\(coordinates.withUnsafeBytes(wyhash))")
        if pins { print("terminal-formatter-pins points=\(positions.count) nodes=\(positions.runCount)") }
    }

    static func run(_ options: Arguments) throws {
        try options.validate(["terminal-cols", "terminal-rows", "loops", "unwrap", "pin-map", "region", "mode", "emit", "chunk"])
        let mode = try options.value("mode", "format", allowed: ["noop", "format", "report", "roundtrip"])
        let region = try options.value("region", "screen", allowed: ["active", "screen", "history"])
        let emit = try options.value("emit", "vt", allowed: ["plain", "vt", "html"])
        let unwrap = try options.flag("unwrap")
        let pins = try options.flag("pin-map")
        let columns = try options.number("terminal-cols", UInt16(80))
        let rows = try options.number("terminal-rows", UInt16(24))
        let chunk = try options.number("chunk", terminalReadChunk)
        let loops = try options.number("loops", 25)
        let replay = try ReplayGrid(columns: columns, rows: rows)
        try replay.feed(options.data(), chunk: chunk)
        if mode == "noop" { return }
        let formatter = FormatterBenchmark()
        let interval = ReplayInterval(options.action)
        defer { interval.end() }
        let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        for _ in 0..<(mode == "format" ? loops : 1) {
            try formatter.format(replay.grid, region: region, emit: emit, unwrap: unwrap, pins: pins)
        }
        let elapsed = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start
        if mode == "report" { formatter.report(replay.grid, emit: emit, region: region, pins: pins) }
        if mode == "format" { print("terminal-formatter loops=\(loops) format_ns=\(elapsed) bytes=\(formatter.output.count)") }
        if mode == "roundtrip" {
            guard emit == "vt" else { throw ReplayError("Roundtrip requires --emit=vt") }
            let first = formatter.output
            let second = try ReplayGrid(columns: columns, rows: rows)
            second.feed(first, chunk: chunk)
            try formatter.format(second.grid, region: "screen", emit: emit, unwrap: unwrap, pins: false)
            let equal = first == formatter.output
            print("terminal-formatter roundtrip emit=vt bytes=\(first.count) replay_bytes=\(formatter.output.count) equal=\(equal)")
            if !equal { throw ReplayError("VT roundtrip mismatch") }
        }
    }
}
