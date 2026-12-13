import Foundation
import GhosttyKit
import os

/// Mark the measured work in Instruments after fixture loading and setup.
struct ReplayInterval {
    private static let log = OSSignposter(subsystem: "terminal.replay", category: .pointsOfInterest)
    private let state: OSSignpostIntervalState

    init(_ action: String) {
        state = Self.log.beginInterval("ghostty", id: Self.log.makeSignpostID(), "\(action, privacy: .public)")
    }

    func end() { Self.log.endInterval("ghostty", state) }
}

@main struct Replay {
    static func main() {
        do {
            let options = try Arguments(Array(CommandLine.arguments.dropFirst()))
            switch options.action {
            case "is-symbol", "codepoint-width", "grapheme-break": try ParserBenchmark.unicode(options)
            case "apc-parser": try ParserBenchmark.apc(options)
            case "osc-parser": try ParserBenchmark.osc(options)
            case "hyperlink-map": try HyperlinkBenchmark.run(options)
            case "scrollback-compression": try CompressionBenchmark.scrollback(options)
            case "page-compression": try CompressionBenchmark.pages(options)
            case "screen-clone": try ScreenBenchmark(options).run()
            case "terminal-resize": try ResizeBenchmark.run(options)
            case "terminal-stream":
                try options.validate(["terminal-cols", "terminal-rows", "chunk"])
                let replay = try ReplayGrid(columns: options.number("terminal-cols", 120), rows: options.number("terminal-rows", 80),
                                            budget: ReplayGrid.defaultHistoryBytes)
                let data = try options.data()
                let chunk = try options.number("chunk", 65536)
                let interval = ReplayInterval(options.action)
                defer { interval.end() }
                let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                replay.feed(data, chunk: chunk)
                let elapsed = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start
                print("terminal-stream bytes=\(data.count) stream_ns=\(elapsed) rows=\(replay.grid.textView().grid.pointee.total_rows)")
            case "terminal-parser":
                try options.validate([])
                let data = try options.data()
                var header = VTHeader()
                header.state = VTStateMachine.State.ground.rawValue
                var token = VTToken()
                let interval = ReplayInterval(options.action)
                defer { interval.end() }
                let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                data.withUnsafeBytes { raw in
                    let bytes = raw.bindMemory(to: UInt8.self)
                    withUnsafeMutablePointer(to: &header) { state in
                        withUnsafeMutablePointer(to: &token) { output in
                            let parser = VTInputDecoder(header: state, token: output)
                            for index in bytes.indices {
                                _ = parser.read(bytes.baseAddress! + index, count: 1, mode: .parser)
                            }
                        }
                    }
                }
                let elapsed = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start
                print("terminal-parser bytes=\(data.count) parse_ns=\(elapsed) state=\(header.state)")
            case "terminal-formatter": try FormatterBenchmark.run(options)
            default: throw ReplayError("Unknown benchmark +\(options.action)")
            }
        } catch {
            FileHandle.standardError.write(Data("benchmark failed: \(error)\n".utf8))
            exit(1)
        }
    }
}
