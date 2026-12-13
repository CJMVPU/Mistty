// DECRPSS reports foreground and background after the graphic flags. Underline
// style uses a colon subparameter. This query omits the underline color.
nonisolated extension TerminalReportWriter {
    static let maximumRenditionBytes = 58

    mutating func reportRendition(_ style: UnsafeRawPointer) {
        typealias Flag = PageStyleKeys.Flag
        let keys = PageStyleKeys()
        let flags = keys.flags(style)
        append(UInt8(ascii: "0"))
        if flags & Flag.bold != 0 { parameter(1) }
        if flags & Flag.faint != 0 { parameter(2) }
        if flags & Flag.italic != 0 { parameter(3) }
        let underline = (flags & Flag.underline) >> 8
        if underline > 0 { parameter(4) }
        if underline > 1 {
            append(UInt8(ascii: ":"))
            decimal(Int64(underline))
        }
        if flags & Flag.overline != 0 { parameter(53) }
        if flags & Flag.blink != 0 { parameter(5) }
        if flags & Flag.inverse != 0 { parameter(7) }
        if flags & Flag.invisible != 0 { parameter(8) }
        if flags & Flag.strikethrough != 0 { parameter(9) }
        reportColor(keys.color(style, at: .foreground), foreground: true)
        reportColor(keys.color(style, at: .background), foreground: false)
    }

    private mutating func reportColor(_ color: UInt64, foreground: Bool) {
        let prefix: Int64 = foreground ? 38 : 48
        let first = Int64((color >> 8) & 255)
        switch PageStyleKeys.ColorKind(rawValue: UInt8(truncatingIfNeeded: color)) {
        case .palette:
            if first < 8 {
                parameter((foreground ? 30 : 40) + first)
            } else if first < 16 {
                parameter((foreground ? 90 : 100) + first - 8)
            } else {
                parameter(prefix)
                append(UInt8(ascii: ":"))
                append(UInt8(ascii: "5"))
                append(UInt8(ascii: ":"))
                decimal(first)
            }
        case .rgb:
            parameter(prefix)
            append(UInt8(ascii: ":"))
            append(UInt8(ascii: "2"))
            append(UInt8(ascii: ":"))
            append(UInt8(ascii: ":"))
            decimal(first)
            append(UInt8(ascii: ":"))
            decimal(Int64((color >> 16) & 255))
            append(UInt8(ascii: ":"))
            decimal(Int64((color >> 24) & 255))
        default: break
        }
    }
}
