// DECRQSS replies are framed with DCS and ST. The validity digit is
// published only once the entire setting and terminator fit the output.
nonisolated enum TerminalStatusString: UInt8 {
    case unsupported, rendition, cursorStyle, verticalMargins, horizontalMargins

    init(_ bytes: UnsafeBufferPointer<UInt8>) {
        if bytes.count == 2 && bytes[0] == 0x20 && bytes[1] == 0x71 { self = .cursorStyle; return }
        guard bytes.count == 1 else { self = .unsupported; return }
        switch bytes[0] {
        case 0x6d: self = .rendition
        case 0x72: self = .verticalMargins
        case 0x73: self = .horizontalMargins
        default: self = .unsupported
        }
    }

    private func write(cursor: UnsafePointer<ActiveCursorStorage>, modes: TerminalModeStorage, geometry: TerminalGeometry,
                       into bytes: UnsafeMutableBufferPointer<UInt8>) -> Int {
        var report = TerminalReportWriter(bytes: bytes, count: 5)
        let margins = geometry.scrolling_region
        switch self {
        case .rendition:
            withUnsafePointer(to: cursor.pointee.style) { report.reportRendition($0) }
            report.append(UInt8(ascii: "m"))
        case .cursorStyle:
            let shape = CursorShape(rawValue: cursor.pointee.cursor_style)!
            report.append(UInt8(ascii: "0") + shape.control(blinking: modes.values & TerminalMode.cursorBlinking.mask != 0))
            report.append(UInt8(ascii: " "))
            report.append(UInt8(ascii: "q"))
        case .verticalMargins:
            report.decimal(Int64(margins.top) + 1)
            report.parameter(Int64(margins.bottom) + 1)
            report.append(UInt8(ascii: "r"))
        case .horizontalMargins:
            if modes.values & TerminalMode.enableLeftAndRightMargin.mask != 0 {
                report.decimal(Int64(margins.left) + 1)
                report.parameter(Int64(margins.right) + 1)
                report.append(UInt8(ascii: "s"))
            }
        case .unsupported: break
        }
        bytes[0] = 0x1b
        bytes[1] = UInt8(ascii: "P")
        bytes[2] = report.count > 5 ? UInt8(ascii: "1") : UInt8(ascii: "0")
        bytes[3] = UInt8(ascii: "$")
        bytes[4] = UInt8(ascii: "r")
        report.append(0x1b)
        report.append(0x5c)
        return report.count
    }

    func encode(cursor: UnsafePointer<ActiveCursorStorage>, modes: TerminalModeStorage, geometry: TerminalGeometry,
                into output: UnsafeMutableBufferPointer<UInt8>) -> Int {
        let maximum = 5 + TerminalReportWriter.maximumRenditionBytes + 1 + 2
        if output.count >= maximum { return write(cursor: cursor, modes: modes, geometry: geometry, into: output) }
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: maximum) { scratch in
            let count = write(cursor: cursor, modes: modes, geometry: geometry, into: scratch)
            let start = output.count < count ? 5 : 0
            let end = min(output.count, count)
            if start < end { (output.baseAddress! + start).update(from: scratch.baseAddress! + start, count: end - start) }
            return count
        }
    }
}
