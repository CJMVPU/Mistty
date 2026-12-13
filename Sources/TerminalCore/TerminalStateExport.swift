// State surrounding the active screen during a VT replay or HTML export.
// The caller commits each section's source pin only after its writer succeeds.
nonisolated enum TerminalStateExport {
    static func palette(_ colors: UnsafePointer<UInt32>, html: Bool, into out: inout PageTextOutput) throws {
        if html { try out.literal("<style>:root{", at: 0) }
        for index in 0..<256 {
            try out.stateReport { report in
                if html { report.literal("--vt-palette-") } else { report.literal("\u{1b}]4;") }
                report.decimalByte(UInt32(index))
                if html { report.literal(": #") } else { report.literal(";rgb:") }
                let rgb = colors[index]
                for channel in 0..<3 {
                    if !html && channel > 0 { report.append(47) }
                    let byte = UInt8(truncatingIfNeeded: rgb >> (channel * 8))
                    report.append(hex(byte >> 4))
                    report.append(hex(byte & 15))
                }
                if html { report.append(59) } else { report.literal("\u{1b}\\") }
            }
        }
        if html { try out.literal("}</style>", at: 0) }
    }

    private static func hex(_ digit: UInt8) -> UInt8 { digit < 10 ? 48 + digit : 87 + digit }

    static func modes(_ values: UInt64, defaults: UInt64, into out: inout PageTextOutput) throws {
        let changed = values ^ defaults
        guard changed != 0 else { return }
        for (index, mode) in TerminalMode.allCases.enumerated() {
            let mask = UInt64(1) << index
            guard changed & mask != 0 else { continue }
            try out.stateReport { report in
                report.beginCSI()
                if mode.rawValue & 0x8000 == 0 { report.append(63) }
                report.decimal(Int64(mode.rawValue & 0x7fff))
                report.append(values & mask == 0 ? 108 : 104)
            }
        }
    }

    static func tabStops(_ bits: UnsafePointer<UInt8>, columns: Int, into out: inout PageTextOutput) throws {
        try out.literal("\u{1b}[3g", at: 0)
        var start = 0
        while start < columns, let stop = TerminalTabStops.find(in: bits, from: start, through: columns - 1) {
            start = stop + 1
            try out.stateReport { report in
                report.beginCSI()
                report.decimal(Int64(start))
                report.literal("G\u{1b}H")
            }
        }
        try out.literal("\u{1b}[H", at: 0)
    }

    static func restore(margins grid: TerminalGeometry?, keyboard: Bool, directory: UnsafePointer<UInt8>?,
                        length: Int, into out: inout PageTextOutput) throws {
        if let grid {
            let region = grid.scrolling_region
            try margins(start: region.top, end: region.bottom, dimension: grid.rows, final: 114, into: &out)
            try margins(start: region.left, end: region.right, dimension: grid.cols, final: 115, into: &out)
        }
        if keyboard { try out.literal("\u{1b}[>4;2m", at: 0) }
        if let directory { try writeDirectory(directory, count: length, into: &out) }
    }

    private static func margins(start: UInt16, end: UInt16, dimension: UInt16, final: UInt8, into out: inout PageTextOutput) throws {
        guard start != 0 || Int(end) + 1 != Int(dimension) else { return }
        try out.stateReport { report in
            report.beginCSI()
            report.decimal(Int64(start) + 1)
            report.parameter(Int64(end) + 1)
            report.append(final)
        }
    }

    private static func writeDirectory(_ path: UnsafePointer<UInt8>, count: Int, into out: inout PageTextOutput) throws {
        try out.literal("\u{1b}]7;", at: 0)
        try out.append(path, count: count, at: 0)
        // Existing saved sessions include the OSC 7 payload's trailing NUL.
        try out.literal("\0\u{1b}\\", at: 0)
    }
}

private nonisolated extension PageTextOutput {
    // All individual formatted commands above fit in 32 bytes. Long OSC 7
    // paths use the normal multi-chunk byte writer.
    mutating func stateReport(_ body: (inout TerminalReportWriter) -> Void) throws {
        if bytes.count - count < 32 { try flush() }
        var report = TerminalReportWriter(bytes: .init(rebasing: bytes[count...]))
        body(&report)
        count += report.count
    }
}
