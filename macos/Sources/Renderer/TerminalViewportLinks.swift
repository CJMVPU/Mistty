/// Associate matches with the exact captured cells, including wrapped rows and UTF-8 tails.
nonisolated extension TerminalViewportFrame {
    func scanLinks(_ pattern: PointerPattern, visit: (ArraySlice<UInt64>) -> Bool) {
        var text = [UInt8](), points = [UInt64]()
        guard PageTextOutput.stream(trackPoints: true, previousPoint: 0, write: { bytes, map, count in
            text.append(contentsOf: UnsafeBufferPointer(start: bytes, count: count))
            points.append(contentsOf: UnsafeBufferPointer(start: map, count: count))
            return true
        }, body: { output in
            for (index, row) in rows.enumerated() { try row.text.encode(row: index, into: &output, skipSpacers: true) }
        }) else { return }
        _ = text.withUnsafeBufferPointer { bytes in
            pattern.scan(bytes) { visit(points[$0]) }
        }
    }
}
