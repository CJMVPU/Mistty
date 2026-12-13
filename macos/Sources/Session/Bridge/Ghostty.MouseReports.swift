import GhosttyKit

/// A wheel event emits at most one vertical and one horizontal report. Keep
/// just the repetition count while the screen is borrowed.
nonisolated final class WheelOutput {
    enum Request {
        case key(StaticString)
        case report(ghostty_pointer_report_s, UInt16)
    }
    var requests: [(Request, UInt)] = []
}

extension Ghostty.SurfaceCallbackContext {
    func sendWheel(_ output: WheelOutput) {
        for (request, count) in output.requests {
            switch request {
            case .key(let bytes):
                bytes.withUTF8Buffer { writeRepeated($0, count: count) }
            case .report(let report, let mods):
                sendMouseReport(report, mods: mods, count: count)
            }
        }
    }

    func sendMouseReport(_ report: ghostty_pointer_report_s, mods: UInt16, count: UInt = 1) {
        guard report.tracking != 0 else { return }
        let current = status.pointee
        let size = current.layout.geometry
        let grid = current.layout.grid
        let geometry = TerminalMouseReporter.Geometry(width: Int(size.screen.width), height: Int(size.screen.height),
            left: Int(size.padding.left), top: Int(size.padding.top), cellWidth: Int(size.cell.width), cellHeight: Int(size.cell.height),
            columns: Int(grid.columns), rows: Int(grid.rows))
        let event = TerminalMouseReporter.Event(tracking: report.tracking, format: report.format, action: report.action,
            button: report.button, modifiers: mods, dragging: current.pressed_buttons != 0, x: current.pointer_x, y: report.y)
        guard let packet = mouseReporter.packet(event, in: geometry) else { return }
        packet.withUnsafeBufferPointer { writeRepeated($0, count: count) }
    }

    private func writeRepeated(_ bytes: UnsafeBufferPointer<UInt8>, count: UInt) {
        guard let worker = workers?.io, !status.pointee.read_only, let start = bytes.baseAddress, !bytes.isEmpty else { return }
        let limit = max(1, UInt(16_384 / bytes.count))
        var remaining = count
        while remaining > 0 {
            let chunk = min(remaining, limit)
            guard worker.enqueueWrite(count: Int(chunk) * bytes.count, fill: { destination in
                for index in 0..<Int(chunk) {
                    (destination + index * bytes.count).initialize(from: start, count: bytes.count)
                }
            }) else { break }
            remaining -= chunk
        }
    }
}
