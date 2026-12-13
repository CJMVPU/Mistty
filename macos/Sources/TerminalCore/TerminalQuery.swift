nonisolated enum QueryEffect: UInt8 { case bytes, size, title, color, visibility, unsupportedAttributes, none }

private nonisolated extension QueryResult {
    init(_ effect: QueryEffect, length: Int = 0) { self.init(stable: nil, length: length, effect: effect.rawValue) }
    init(_ fixed: TerminalFixedReport) {
        let literal = fixed.text
        self.init(stable: literal.utf8Start, length: literal.utf8CodeUnitCount, effect: QueryEffect.bytes.rawValue)
    }
}

// Hosts supply optional attributes, version and size. Deferred GUI reports
// are completed by the thread that owns the window or PTY geometry.
nonisolated enum VTQuery: UInt8 {
    case status, attributes, mode, keyboard, version, size, inBand, statusString

    func answer(number: UInt16, ansi: Bool, state: QueryState, output: UnsafeMutableBufferPointer<UInt8>) -> QueryResult {
        let bytes = output.baseAddress!
        switch self {
        case .statusString:
            let request = TerminalStatusString(rawValue: UInt8(number))!
            return .init(.bytes, length: request.encode(cursor: state.cursor, modes: state.modes.pointee,
                                                       geometry: state.geometry.pointee, into: output))
        case .status:
            switch TerminalDeviceStatus(rawValue: number)! {
            case .operatingStatus: return .init(.operatingStatus)
            case .cursorPosition:
                guard output.count >= 15 else { return .init(.bytes, length: 15) }
                return .init(.bytes, length: cursorPositionReport(state.cursor, state.modes, state.geometry, bytes))
            case .colorScheme:
                if state.gui { return .init(.color) }
                return .init(state.scheme == 1 ? .colorDark : .colorLight)
            case .visibility:
                if state.gui { return .init(.visibility) }
                return .init(state.visible ? .visible : .hidden)
            }
        case .attributes:
            if state.gui {
                switch number {
                case 0: return .init(state.clipboard ? .primaryAttributesClipboard : .primaryAttributes)
                case 1: return .init(.secondaryAttributes)
                default: return .init(.unsupportedAttributes)
                }
            }
            return state.attributes.encode(number, into: output)
        case .mode:
            guard output.count >= 12 else { return .init(.bytes, length: 12) }
            return .init(.bytes, length: terminalModeReply(number, ansi, state.modes.pointee.values, state.clipboard, bytes))
        case .keyboard:
            guard output.count >= 6 else { return .init(.bytes, length: 6) }
            var report = TerminalReportWriter(bytes: output)
            report.literal("\u{1b}[?")
            report.decimal(Int64(state.keyboard))
            report.append(UInt8(ascii: "u"))
            return .init(.bytes, length: report.count)
        case .version:
            let fallback: StaticString = "libghostty"
            let count = state.length == 0 ? fallback.utf8CodeUnitCount : state.length
            guard count <= (state.gui ? 282 : 281) else { return .init(.none) }
            return Self.framed("\u{1b}P>|", text: state.length == 0 ? fallback.utf8Start : state.text, count: count, into: output)
        case .size, .inBand:
            if self == .size && number == 3 {
                if state.gui { return .init(.title) }
                return .init(.bytes, length: Self.titleReply(.init(start: state.text, count: state.length), into: output))
            }
            let style: UInt8 = self == .inBand ? 0 : UInt8(number + 1)
            if state.gui { return .init(.size, length: Int(style)) }
            guard output.count >= 64 else { return .init(.bytes, length: 64) }
            let size = state.size
            return .init(.bytes, length: encodeTerminalSizeReport(style, size.rows, size.cols, size.cell_width, size.cell_height, bytes))
        }
    }

    private func cursorPositionReport(_ cursor: UnsafePointer<ActiveCursorStorage>, _ modes: UnsafePointer<TerminalModeStorage>,
                                      _ geometry: UnsafePointer<TerminalGeometry>, _ output: UnsafeMutablePointer<UInt8>) -> Int {
        let origin = modes.pointee.enabled(.origin)
        let margins = geometry.pointee.scrolling_region
        let row = max(0, Int64(cursor.pointee.y) - (origin ? Int64(margins.top) : 0)) + 1
        let column = max(0, Int64(cursor.pointee.x) - (origin ? Int64(margins.left) : 0)) + 1
        var report = TerminalReportWriter(bytes: .init(start: output, count: 15))
        report.beginCSI()
        report.decimal(row)
        report.parameter(column)
        report.append(UInt8(ascii: "R"))
        return report.count
    }

    static func titleReply(_ title: UnsafeBufferPointer<UInt8>, into output: UnsafeMutableBufferPointer<UInt8>) -> Int {
        framed("\u{1b}]l", text: title.baseAddress, count: title.count, into: output).length
    }

    private static func framed(_ prefix: StaticString, text: UnsafePointer<UInt8>?, count: Int, into output: UnsafeMutableBufferPointer<UInt8>) -> QueryResult {
        let length = prefix.utf8CodeUnitCount + count + 2
        guard length <= output.count else { return .init(.bytes, length: length) }
        var report = TerminalReportWriter(bytes: output)
        report.literal(prefix)
        if count > 0 {
            (output.baseAddress! + report.count).update(from: text!, count: count)
            report.count += count
        }
        report.literal("\u{1b}\\")
        return .init(.bytes, length: report.count)
    }
}

private nonisolated extension QueryAttributes {
    func encode(_ number: UInt16, into output: UnsafeMutableBufferPointer<UInt8>) -> QueryResult {
        var report = TerminalReportWriter(bytes: output)
        switch number {
        case 0:
            // A custom DA1 can carry arbitrarily many feature codes. The caller
            // reserves once if the reply exceeds its normal inline buffer.
            let items = UnsafeBufferPointer(start: features, count: count)
            if output.count < 9 || count > (output.count - 9) / 6 {
                func digits(_ value: UInt16) -> Int {
                    if value < 10 { return 1 }
                    if value < 100 { return 2 }
                    if value < 1000 { return 3 }
                    return value < 10000 ? 4 : 5
                }
                let required = items.reduce(4 + digits(level)) { $0 + 1 + digits($1) }
                guard output.count >= required else { return .init(.bytes, length: required) }
            }
            report.literal("\u{1b}[?")
            report.decimal(Int64(level))
            for feature in items { report.parameter(Int64(feature)) }
            report.append(UInt8(ascii: "c"))
        case 1:
            guard output.count >= 21 else { return .init(.bytes, length: 21) }
            report.literal("\u{1b}[>")
            report.decimal(Int64(device))
            report.parameter(Int64(firmware))
            report.parameter(Int64(cartridge))
            report.append(UInt8(ascii: "c"))
        default:
            guard output.count >= 14 else { return .init(.bytes, length: 14) }
            report.literal("\u{1b}P!|")
            for shift in stride(from: 28, through: 0, by: -4) {
                let digit = UInt8((unit >> shift) & 15)
                report.append(digit < 10 ? digit + 48 : digit + 55)
            }
            report.literal("\u{1b}\\")
        }
        return .init(.bytes, length: report.count)
    }
}
