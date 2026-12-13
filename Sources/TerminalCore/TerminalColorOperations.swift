/// Applies an OSC list in wire order to the terminal's live colors. Xterm
/// returns one terminated reply per query; Kitty returns one for the list.
nonisolated struct TerminalColorOperations {
    let state: UnsafeMutablePointer<TerminalColorBatchStorage>
    let kitty: Bool
    let depth: UInt8
    let bell: Bool
    var beganKittyReply = false

    var window: Bool { state.pointee.changed != nil }

    func dynamic(_ target: UInt16) -> UnsafeMutablePointer<TerminalDynamicColor>? {
        switch (kitty, target) {
        case (false, 522), (true, 256): state.pointee.foreground
        case (false, 523), (true, 257): state.pointee.background
        case (false, 524), (true, 260): state.pointee.cursor
        default: nil
        }
    }

    func current(_ slot: UnsafePointer<TerminalDynamicColor>) -> UInt32 {
        slot.pointee.override_rgb == .max ? slot.pointee.default_rgb : slot.pointee.override_rgb
    }

    func change(_ target: UInt16, rgb: UInt32?) {
        let value: UInt32
        if target < 256 {
            let index = Int(target)
            let bit = UInt64(1) << (index % 64)
            if let rgb {
                value = rgb
                state.pointee.modified[index / 64] |= bit
            } else {
                value = state.pointee.original.pointee![index] & 0xffffff
                state.pointee.modified[index / 64] &= ~bit
            }
            state.pointee.palette[index] = value
            state.pointee.flags.pointee |= state.pointee.palette_dirty_mask
        } else if let slot = dynamic(target) {
            slot.pointee.override_rgb = rgb ?? .max
            value = current(slot)
        } else {
            state.pointee.unsupported?(state.pointee.context, (rgb == nil ? OSCColorAction.reset : .set).rawValue, target)
            value = rgb ?? .max
        }
        if !kitty, value != .max { state.pointee.changed?(state.pointee.context, target, value) }
    }

    func resetPalette() {
        for word in 0..<4 {
            var bits = state.pointee.modified[word]
            while bits != 0 {
                let bit = bits.trailingZeroBitCount
                change(UInt16(word * 64 + bit), rgb: nil)
                bits &= bits - 1
            }
        }
    }

    func terminate(_ report: inout TerminalReportWriter) {
        if bell { report.append(7) } else { report.append(27); report.append(92) }
    }

    mutating func query(_ target: UInt16, buffer: UnsafeMutableBufferPointer<UInt8>, fields: UnsafeMutableBufferPointer<UInt8>) -> Bool {
        guard depth != 0 || (kitty && window) else { return true }
        var report = TerminalReportWriter(bytes: buffer)
        var numFields = 0
        func field(_ end: Int, padding: Bool = false) {
            fields[numFields] = UInt8(end) | (padding ? 0x80 : 0)
            numFields += 1
        }
        func beginKittyReply() {
            if !beganKittyReply {
                report.literal("\u{1b}]21")
                beganKittyReply = true
            }
        }

        // The window acknowledges even an unsupported Kitty query with an
        // empty OSC 21. The headless stream only reports supported keys.
        if kitty && window { beginKittyReply() }
        let value: UInt32
        if target < 256 {
            value = state.pointee.palette[Int(target)] & 0xffffff
        } else if let slot = dynamic(target) {
            var rgb = current(slot)
            if !kitty && target == 524 && rgb == .max { rgb = current(state.pointee.foreground) }
            value = rgb
        } else {
            state.pointee.unsupported?(state.pointee.context, OSCColorAction.query.rawValue, target)
            return report.count == 0 || state.pointee.append(state.pointee.context, buffer.baseAddress!, report.count)
        }

        if kitty {
            beginKittyReply()
            report.append(59)
            switch target {
            case 256: report.literal("foreground")
            case 257: report.literal("background")
            case 260: report.literal("cursor")
            default: report.decimal(Int64(target))
            }
            report.append(61)
        } else {
            guard value != .max else { return true }
            report.literal("\u{1b}]")
            if target < 256 {
                report.literal("4;")
                field(report.count)
                report.decimal(Int64(target))
            } else {
                field(report.count)
                report.decimal(Int64(target - 512))
            }
            field(report.count)
            report.append(59)
        }
        if value != .max {
            report.literal("rgb:")
            field(report.count)
            for channel in 0..<3 {
                if channel > 0 { report.append(47); field(report.count) }
                let byte = UInt8(truncatingIfNeeded: value >> (channel * 8))
                let wide = !kitty && depth == 16
                let digits = wide ? 4 : 2
                let start = report.count
                report.hexByte(byte)
                if wide { report.hexByte(byte) }
                let significant = byte == 0 ? 1 : (byte < 16 ? digits - 1 : digits)
                if significant < digits { field(start + digits - significant, padding: true) }
                field(report.count)
            }
        }
        if !kitty {
            terminate(&report)
            if window {
                field(report.count)
                return state.pointee.append_xterm(state.pointee.context, buffer.baseAddress!, report.count, fields.baseAddress!, numFields)
            }
        }
        return state.pointee.append(state.pointee.context, buffer.baseAddress!, report.count)
    }

    mutating func apply(_ words: UnsafeBufferPointer<UInt64>, buffer: UnsafeMutableBufferPointer<UInt8>, fields: UnsafeMutableBufferPointer<UInt8>) -> Bool {
        for word in words {
            let target = UInt16(truncatingIfNeeded: word >> 24)
            switch OSCColorAction(rawValue: UInt8(truncatingIfNeeded: word >> 40))! {
            case .query: if !query(target, buffer: buffer, fields: fields) { return false }
            case .set:
                // The decoder packs RRGGBB. The palette stores red in the low byte.
                let rgb = UInt32(truncatingIfNeeded: word)
                change(target, rgb: ((rgb >> 16) & 255) | (rgb & 0xff00) | ((rgb & 255) << 16))
            case .reset: change(target, rgb: nil)
            case .resetPalette: resetPalette()
            case .resetSpecial: state.pointee.unsupported?(state.pointee.context, OSCColorAction.resetSpecial.rawValue, target)
            }
        }
        guard beganKittyReply else { return true }
        var end = TerminalReportWriter(bytes: buffer)
        terminate(&end)
        return state.pointee.append(state.pointee.context, buffer.baseAddress!, end.count)
    }
}

private nonisolated extension TerminalReportWriter {
    mutating func hexByte(_ byte: UInt8) {
        let high = byte >> 4, low = byte & 15
        append(high < 10 ? 48 + high : 87 + high)
        append(low < 10 ? 48 + low : 87 + low)
    }
}
