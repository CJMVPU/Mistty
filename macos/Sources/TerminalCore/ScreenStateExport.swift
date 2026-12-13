// Restore the cursor first, since replaying its edge cell can change the
// current rendition. Hyperlink, protection, keyboard and charsets follow.
nonisolated extension TerminalDocumentExport {
    func formatCursor(to sink: UnsafePointer<ExportSink>) -> Bool {
        let screen = grid.activeStorage
        let active = screen.activeCursor
        let current = active.cursor.pointee
        let x = current.x
        let geometry = grid.geometry.pointee
        let right = geometry.scrolling_region.right
        let useMargin = sections.contains(.scrollingRegion) && sections.contains(.modes) && x <= right
        let wrapColumn = useMargin ? right : geometry.cols - 1
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 512) { bytes in
            var out = ScreenStateOutput(sink: sink, report: TerminalReportWriter(bytes: bytes))
            do {
                if sections.contains(.cursor) {
                    let replay = current.pending_wrap != 0 && x == wrapColumn
                    let tail = replay && current.page_cell.pointee & CellWord.wide == 2 << 42
                    out.report.beginCSI()
                    out.report.decimal(Int64(current.y) + 1)
                    out.report.parameter(Int64(x) + (tail ? 0 : 1))
                    out.report.append(72)
                    if replay {
                        try out.flush()
                        var region = PageTextOptions(columns: 0, rows: 0, startX: x, startY: active.pin.y,
                                                     endX: x, endY: active.pin.y, unwrap: unwrap, trim: trim)
                        guard active.page(active.pin).pointee.format(&region, to: sink.pointee) else { return false }
                    }
                }
                if sections.contains(.style) {
                    TerminalExportStyle(UnsafeRawPointer(active.cursor.pointer(to: \.style)!)).vt(into: &out.report, palette: nil)
                }
                if sections.contains(.hyperlink), let hyperlink = current.hyperlink {
                    let link = OwnedCursorLink.view(hyperlink)
                    out.report.literal("\u{1b}]8;")
                    if let id = link.explicit_id {
                        out.report.literal("id=")
                        try out.append(id, count: link.id_length, leaving: 1)
                    }
                    out.report.append(59)
                    // Leave room for ST and the fixed-size state that follows.
                    try out.append(link.uri, count: link.uri_length, leaving: 32)
                    out.report.literal("\u{1b}\\")
                }
                if sections.contains(.protection), current.protected_cell != 0 { out.report.literal("\u{1b}[1\"q") }
                let keyboard = screen.keyboard.pointee.current
                if sections.contains(.kittyKeyboard), keyboard != 0 {
                    out.report.literal("\u{1b}[=")
                    out.report.decimalByte(UInt32(keyboard))
                    out.report.literal(";1u")
                }
                if sections.contains(.charsets) { restoreCharsets(screen.charset.pointee, into: &out.report) }
                try out.flush()
                return true
            } catch {
                return false
            }
        }
    }

    private func restoreCharsets(_ sets: UInt16, into out: inout TerminalReportWriter) {
        for slot in 0..<4 {
            let charset = (sets >> (slot * 2)) & 3
            let final: UInt8
            switch charset {
            case 1: final = 66 // ASCII
            case 2: final = 65 // British
            case 3: final = 48 // DEC special graphics
            default: continue
            }
            out.append(0x1b)
            out.append(40 + UInt8(slot))
            out.append(final)
        }
        switch (sets >> 8) & 3 {
        case 1: out.append(14)
        case 2: out.literal("\u{1b}n")
        case 3: out.literal("\u{1b}o")
        default: break
        }
        switch (sets >> 10) & 3 {
        case 1: out.literal("\u{1b}~")
        case 3: out.literal("\u{1b}|")
        default: break
        }
    }
}

private nonisolated struct ScreenStateOutput {
    let sink: UnsafePointer<ExportSink>
    var report: TerminalReportWriter

    mutating func flush() throws {
        if report.count > 0 {
            try write(report.bytes.baseAddress!, count: report.count)
            report.count = 0
        }
    }

    // An existing OSC 8 field can be written directly from its borrowed
    // storage. Only small fields share the scratch buffer with the controls.
    mutating func append(_ bytes: UnsafePointer<UInt8>, count: Int, leaving room: Int) throws {
        let available = report.bytes.count - room
        if count > available - report.count {
            try flush()
            if count > available {
                try write(bytes, count: count)
                return
            }
        }
        if count > 0 {
            (report.bytes.baseAddress! + report.count).update(from: bytes, count: count)
            report.count += count
        }
    }

    private func write(_ bytes: UnsafePointer<UInt8>, count: Int) throws {
        guard sink.pointee.write(sink.pointee.context, bytes, nil, count) else { throw PageTextOutput.Failure.write }
    }
}
