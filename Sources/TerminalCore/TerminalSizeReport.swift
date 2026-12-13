private nonisolated enum TerminalSizeQuery: UInt8 {
    case inBand, windowPixels, cellPixels, textArea
}

/// The largest mode 2048 reply fits in 64 bytes for 16-bit cell counts and
/// 32-bit cell dimensions. Only the completed packet is written to the PTY.
public nonisolated func encodeTerminalSizeReport(
    _ style: UInt8, _ rows: UInt16, _ columns: UInt16, _ cellWidth: UInt32, _ cellHeight: UInt32,
    _ output: UnsafeMutablePointer<UInt8>
) -> Int {
    guard let query = TerminalSizeQuery(rawValue: style) else { return 0 }
    var reply = TerminalReportWriter(bytes: .init(start: output, count: 64))
    reply.beginCSI()
    switch query {
    case .inBand, .windowPixels:
        reply.decimal(query == .inBand ? 48 : 4)
        if query == .inBand {
            reply.parameter(Int64(rows))
            reply.parameter(Int64(columns))
        }
        reply.parameter(Int64(rows) * Int64(cellHeight))
        reply.parameter(Int64(columns) * Int64(cellWidth))
    case .cellPixels:
        reply.decimal(6)
        reply.parameter(Int64(cellHeight))
        reply.parameter(Int64(cellWidth))
    case .textArea:
        reply.decimal(8)
        reply.parameter(Int64(rows))
        reply.parameter(Int64(columns))
    }
    reply.append(UInt8(ascii: "t"))
    return reply.count
}
