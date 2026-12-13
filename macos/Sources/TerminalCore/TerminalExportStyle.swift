// A normalized page style. Page-local IDs can change on every page; color
// tags and active payload bytes are sufficient to compare synthesized styles.
nonisolated struct TerminalExportStyle: Equatable {
    var foreground: UInt64 = 0
    var background: UInt64 = 0
    var underlineColor: UInt64 = 0
    var flags: UInt16 = 0

    init(background: UInt64 = 0) { self.background = background }

    init(_ key: UnsafeRawPointer) {
        let keys = PageStyleKeys()
        foreground = keys.color(key, at: .foreground)
        background = keys.color(key, at: .background)
        underlineColor = keys.color(key, at: .underline)
        flags = keys.flags(key)
    }

    private typealias Flag = PageStyleKeys.Flag
    private var underline: UInt16 { (flags & Flag.underline) >> 8 }

    private func color(_ value: UInt64, palette: UnsafePointer<UInt32>?) -> (rgb: Bool, value: UInt32)? {
        let payload = UInt32(value >> 8)
        switch UInt8(truncatingIfNeeded: value) {
        case 1:
            if let palette { return (true, palette[Int(payload)] & 0xffffff) }
            return (false, payload)
        case 2: return (true, payload)
        default: return nil
        }
    }

    func vt(into output: inout TerminalReportWriter, palette: UnsafePointer<UInt32>?) {
        output.literal("\u{1b}[0m")
        if flags & Flag.bold != 0 { output.literal("\u{1b}[1m") }
        if flags & Flag.faint != 0 { output.literal("\u{1b}[2m") }
        if flags & Flag.italic != 0 { output.literal("\u{1b}[3m") }
        if flags & Flag.blink != 0 { output.literal("\u{1b}[5m") }
        if flags & Flag.inverse != 0 { output.literal("\u{1b}[7m") }
        if flags & Flag.invisible != 0 { output.literal("\u{1b}[8m") }
        if flags & Flag.strikethrough != 0 { output.literal("\u{1b}[9m") }
        if flags & Flag.overline != 0 { output.literal("\u{1b}[53m") }
        if underline == 1 { output.literal("\u{1b}[4m") }
        if underline > 1 {
            output.literal("\u{1b}[4:")
            output.append(48 + UInt8(underline))
            output.append(109)
        }
        vtColor(foreground, prefix: "\u{1b}[38;", palette: palette, output: &output)
        vtColor(background, prefix: "\u{1b}[48;", palette: palette, output: &output)
        vtColor(underlineColor, prefix: "\u{1b}[58;", palette: palette, output: &output)
    }

    private func vtColor(_ value: UInt64, prefix: StaticString, palette: UnsafePointer<UInt32>?, output: inout TerminalReportWriter) {
        guard let c = color(value, palette: palette) else { return }
        output.literal(prefix)
        if c.rgb {
            output.literal("2;")
            output.decimalByte(c.value & 255)
            output.append(59)
            output.decimalByte(c.value >> 8 & 255)
            output.append(59)
            output.decimalByte(c.value >> 16)
        } else {
            output.literal("5;")
            output.decimalByte(c.value)
        }
        output.append(109)
    }

    func css(into output: inout TerminalReportWriter, palette: UnsafePointer<UInt32>?) {
        cssColor(foreground, property: "color", palette: palette, output: &output)
        cssColor(background, property: "background-color", palette: palette, output: &output)
        cssColor(underlineColor, property: "text-decoration-color", palette: palette, output: &output)
        if flags & (Flag.underline | Flag.strikethrough | Flag.overline | Flag.blink) != 0 {
            output.literal("text-decoration-line:")
            if underline != 0 { output.literal(" underline") }
            if flags & Flag.strikethrough != 0 { output.literal(" line-through") }
            if flags & Flag.overline != 0 { output.literal(" overline") }
            if flags & Flag.blink != 0 { output.literal(" blink") }
            output.append(59)
        }
        switch underline {
        case 1: output.literal("text-decoration-style: solid;")
        case 2: output.literal("text-decoration-style: double;")
        case 3: output.literal("text-decoration-style: wavy;")
        case 4: output.literal("text-decoration-style: dotted;")
        case 5: output.literal("text-decoration-style: dashed;")
        default: break
        }
        if flags & Flag.bold != 0 { output.literal("font-weight: bold;") }
        if flags & Flag.italic != 0 { output.literal("font-style: italic;") }
        if flags & Flag.faint != 0 { output.literal("opacity: 0.5;") }
        if flags & Flag.invisible != 0 { output.literal("visibility: hidden;") }
        if flags & Flag.inverse != 0 { output.literal("filter: invert(100%);") }
    }

    private func cssColor(_ value: UInt64, property: StaticString, palette: UnsafePointer<UInt32>?, output: inout TerminalReportWriter) {
        guard let c = color(value, palette: palette) else { return }
        output.literal(property)
        if c.rgb {
            output.literal(": rgb(")
            output.decimalByte(c.value & 255)
            output.literal(", ")
            output.decimalByte(c.value >> 8 & 255)
            output.literal(", ")
            output.decimalByte(c.value >> 16)
        } else {
            output.literal(": var(--vt-palette-")
            output.decimalByte(c.value)
        }
        output.literal(");")
    }
}

nonisolated extension TerminalReportWriter {
    mutating func decimalByte(_ value: UInt32) {
        if value >= 100 { append(UInt8(value / 100) + 48) }
        if value >= 10 { append(UInt8(value / 10 % 10) + 48) }
        append(UInt8(value % 10) + 48)
    }
}
