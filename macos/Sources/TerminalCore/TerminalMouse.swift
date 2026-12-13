private nonisolated enum MouseAction: UInt8 {
    case press, release, motion
}

nonisolated enum TerminalMouseButton: Int32 {
    case left = 1, right, middle, four, five, six, seven, eight, nine

    var wireCode: UInt8 {
        switch self {
        case .left: 0
        case .middle: 1
        case .right: 2
        case .four, .five, .six, .seven: UInt8(rawValue - 4) + 64
        case .eight, .nine: UInt8(rawValue - 8) + 128
        }
    }
}

public nonisolated func terminalMouseReports(
    _ tracking: UInt8, _ action: UInt8, _ button: Int32, _ outside: Bool, _ dragging: Bool
) -> Bool {
    guard let action = MouseAction(rawValue: action), let tracking = MouseTracking(rawValue: tracking) else {
        return false
    }
    if outside && action != .release && !(dragging && (tracking == .button || tracking == .any)) {
        return false
    }
    switch tracking {
    case .disabled: return false
    case .x10: return action == .press && (1...3).contains(button)
    case .normal: return action != .motion
    case .button: return button >= 0
    case .any: return true
    }
}

// Coordinates are zero-based cells for grid formats and signed terminal-space
// pixels for SGR-Pixels. The caller supplies 32 writable bytes.
// swiftlint:disable:next function_parameter_count
public nonisolated func encodeTerminalMouse(
    _ rawFormat: UInt8, _ rawAction: UInt8, _ button: Int32, _ modifiers: UInt8,
    _ x: Int32, _ y: Int32, _ output: UnsafeMutablePointer<UInt8>
) -> Int {
    guard let format = MouseWireFormat(rawValue: rawFormat), let action = MouseAction(rawValue: rawAction) else {
        return 0
    }
    let sgr = format == .sgr || format == .sgrPixels
    let code: UInt8
    if button < 0 || (action == .release && !sgr) {
        code = 3
    } else if let button = TerminalMouseButton(rawValue: button) {
        code = button.wireCode
    } else {
        return 0
    }
    let flags = code | modifiers | (action == .motion ? 32 : 0)
    var report = TerminalReportWriter(bytes: .init(start: output, count: 32))
    report.beginCSI()
    switch format {
    case .x10, .utf8:
        report.append(UInt8(ascii: "M"))
        report.append(32 + flags)
        if format == .x10 {
            guard (0...222).contains(x), (0...222).contains(y) else { return 0 }
            report.append(UInt8(x + 33))
            report.append(UInt8(y + 33))
        } else {
            guard let column = Unicode.Scalar(Int(x) + 33), let row = Unicode.Scalar(Int(y) + 33) else { return 0 }
            report.scalar(column)
            report.scalar(row)
        }
    case .sgr, .sgrPixels, .urxvt:
        if sgr { report.append(UInt8(ascii: "<")) }
        report.decimal(Int64(sgr ? flags : flags + 32))
        report.parameter(Int64(x) + (format == .sgrPixels ? 0 : 1))
        report.parameter(Int64(y) + (format == .sgrPixels ? 0 : 1))
        report.append(sgr && action == .release ? UInt8(ascii: "m") : UInt8(ascii: "M"))
    }
    return report.count
}

/// Coordinates have already been mapped through any in-flight smooth scroll.
/// Motion is coalesced by cell except when the client explicitly wants pixels.
nonisolated struct TerminalMouseReporter {
    struct Event {
        let tracking, format, action: UInt8
        let button: Int32
        let modifiers: UInt16
        let dragging: Bool
        let x, y: Float
    }

    struct Geometry {
        let width, height, left, top, cellWidth, cellHeight, columns, rows: Int
    }

    private var previous: (x: Int32, y: Int32)?

    mutating func packet(_ event: Event, in size: Geometry) -> [UInt8]? {
        guard event.x.isFinite, event.y.isFinite, size.cellWidth > 0, size.cellHeight > 0,
              size.columns > 0, size.rows > 0 else { return nil }
        let outside = event.x < 0 || event.y < 0 || event.x > Float(size.width) || event.y > Float(size.height)
        guard terminalMouseReports(event.tracking, event.action, event.button, outside, event.dragging) else { return nil }
        let x = Double(event.x) - Double(size.left)
        let y = Double(event.y) - Double(size.top)
        let column = Int32(min(Double(size.columns - 1), max(0, x) / Double(size.cellWidth)))
        let row = Int32(min(Double(size.rows - 1), max(0, y) / Double(size.cellHeight)))
        let pixels = event.format == MouseWireFormat.sgrPixels.rawValue
        if !pixels, event.action == MouseAction.motion.rawValue, previous?.x == column, previous?.y == row { return nil }
        previous = (column, row)
        var flags: UInt8 = 0
        if event.tracking != MouseTracking.x10.rawValue {
            if event.modifiers & 1 != 0 { flags |= 4 }
            if event.modifiers & 4 != 0 { flags |= 8 }
            if event.modifiers & 2 != 0 { flags |= 16 }
        }
        guard let px = pixels ? Int32(exactly: x.rounded()) : column,
              let py = pixels ? Int32(exactly: y.rounded()) : row else { return nil }
        let packet = [UInt8](unsafeUninitializedCapacity: 32) { bytes, count in
            count = encodeTerminalMouse(event.format, event.action, event.button, flags, px, py, bytes.baseAddress!)
        }
        return packet.isEmpty ? nil : packet
    }
}
