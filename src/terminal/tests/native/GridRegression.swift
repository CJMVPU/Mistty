import Foundation

/// Captured before removing the independent terminal interpreter. Record physical
/// cursor state and hash raw UTF-8 so canonically equivalent spellings stay distinct.
enum GridRegression {
    private struct Trace: Decodable {
        let start, end: [UInt16]
        let bytes: Data?
        let states: [[UInt64]]
    }

    private static let basis: UInt64 = 14_695_981_039_346_656_037
    private static func step(_ hash: UInt64, _ value: UInt64) -> UInt64 { (hash ^ value) &* 1_099_511_628_211 }

    private static func state(_ grid: TerminalGrid) throws -> [UInt64] {
        let read = SurfaceTextRead(view: grid.textView())
        guard let screen = read.snapshot(.screen), let viewport = read.snapshot(.viewport) else {
            throw ReplayError("Cannot export grid")
        }
        let cursor = grid.activeStorage.activeCursor.cursor.pointee
        func hash(_ text: String) -> UInt64 { text.utf8.reduce(basis) { step($0, UInt64($1)) } }
        return [UInt64(cursor.x), UInt64(cursor.y), UInt64(cursor.pending_wrap),
                UInt64(grid.textView().grid.pointee.total_rows), hash(screen.text), hash(viewport.text)]
    }

    static func run(_ directory: URL) throws {
        var hash = basis, packed = basis
        for scalar in UInt32(0)...0x10FFFF {
            let property = UInt64(TerminalGrapheme.property(of: scalar))
            hash = step(hash, property & 0x1FF)
            packed = step(packed, property)
        }
        try check(hash == 11_514_972_738_776_271_398, "Unicode property fingerprint \(hash)")
        try check(packed == 17_073_065_843_030_255_142, "Presentation property fingerprint \(packed)")
        let history = Data((0..<530).map { "line\($0)-界e\u{301} " + String(repeating: "x", count: $0 % 26) + "\r\n" }.joined().utf8)
        let data = try Data(contentsOf: directory.appendingPathComponent("grid.json"))
        let traces = try JSONDecoder().decode([Trace].self, from: data)
        var checkpoints = 0
        for (index, trace) in traces.enumerated() {
            try check(trace.start.count == 2 && trace.end.count == 2 && trace.states.count == (trace.start == trace.end ? 1 : 2),
                      "Invalid trace \(index)")
            for chunk in [4096, 1, 7] {
                let replay = try ReplayGrid(columns: trace.start[0], rows: trace.start[1])
                replay.feed(trace.bytes ?? history, chunk: chunk)
                for (stage, expected) in trace.states.enumerated() {
                    if stage == 1 {
                        let request = GridSizeRequest(cols: trace.end[0], rows: trace.end[1], cell_width: 10, cell_height: 20, has_pixels: true)
                        let result = replay.grid.resizeSession(request)
                        try check(TerminalGridResize.Status(rawValue: result.status) == .resized, "Resize trace \(index)")
                    }
                    let actual = try state(replay.grid)
                    try check(actual == expected, "Trace \(index) chunk \(chunk) stage \(stage) expected \(expected), got \(actual)")
                    checkpoints += 1
                }
            }
        }
        try check(traces.count == 925 && checkpoints == 3582, "Grid checks \(checkpoints)")
        print("Checked \(traces.count) terminal streams, \(checkpoints) states and all Unicode properties")
    }
}
