/// Color specifications shared by configuration, theme palettes and terminal color commands.
nonisolated enum TerminalColorSpecification {
    typealias Bytes = Slice<UnsafeBufferPointer<UInt8>>
    private static let cellForeground = "cell-foreground"
    private static let cellBackground = "cell-background"
    private static let bright = "bright"

    enum Mode: Int32 {
        case rgb, cell, bold, palette

        init?(settingKind: String) {
            switch settingKind {
            case "color": self = .rgb
            case "cell-color": self = .cell
            case "bold-color": self = .bold
            default: return nil
            }
        }

        var specialValues: [String] {
            switch self {
            case .cell: [cellForeground, cellBackground]
            case .bold: [bright]
            case .rgb, .palette: []
            }
        }
    }
    enum Failure: Int32, Error { case invalid = -1, overflow = -2 }

    static func explicitRGB(_ input: String) -> UInt32? {
        var text = input
        return text.withUTF8 { try? rgb($0[...]) }
    }

    static func parse(_ input: UnsafeBufferPointer<UInt8>, mode: Mode,
                      packed: inout UInt32) throws(Failure) -> Int32 {
        let text = input[...]
        if mode == .cell {
            if text.elementsEqual(cellForeground.utf8) { return 1 }
            if text.elementsEqual(cellBackground.utf8) { return 2 }
        }
        if mode == .bold && text.elementsEqual(bright.utf8) { return 3 }
        if mode == .palette {
            guard let equal = text.firstIndex(of: 61) else { throw .invalid }
            let index = try paletteIndex(trim(text[..<equal]))
            packed = UInt32(index) << 24 | (try rgb(text[(equal + 1)...]))
        } else {
            packed = try rgb(text)
        }
        return 0
    }

    private static func rgb(_ raw: Bytes) throws(Failure) -> UInt32 {
        let text = trim(raw)
        guard let first = text.first else { throw .invalid }
        if first == 35 { return try consecutive(text.dropFirst(), hash: true) }
        if let color = TerminalNamedColors.lookup(text) { return color }
        if text.count == 3 || text.count == 6 { return try consecutive(text, hash: false) }

        let intensity = text.starts(with: "rgbi:".utf8)
        guard intensity || text.starts(with: "rgb:".utf8) else { throw .invalid }
        var rest = text.dropFirst(intensity ? 5 : 4)
        var packed: UInt32 = 0
        for component in 0..<3 {
            let end: Int
            if component == 2 {
                end = rest.endIndex
            } else {
                guard let slash = rest.firstIndex(of: 47) else { throw .invalid }
                end = slash
            }
            let digits = rest[..<end]
            let value: UInt32
            if intensity {
                guard let fraction = fraction(digits) else { throw .invalid }
                value = UInt32(fraction * 255)
            } else {
                value = try hex(digits)
            }
            packed = packed << 8 | value
            if component < 2 { rest = rest[(end + 1)...] }
        }
        return packed
    }

    private static func consecutive(_ text: Bytes, hash: Bool) throws(Failure) -> UInt32 {
        let width = text.count / 3
        guard (1...(hash ? 4 : 2)).contains(width), text.count == 3 * width else { throw .invalid }
        var value: UInt32 = 0
        for start in stride(from: text.startIndex, to: text.endIndex, by: width) {
            value = value << 8 | (try hex(text[start..<(start + width)]))
        }
        return value
    }

    private static func hex(_ bytes: Bytes) throws(Failure) -> UInt32 {
        guard (1...4).contains(bytes.count), bytes.first != 95, bytes.last != 95 else { throw .invalid }
        var value: UInt32 = 0
        for byte in bytes where byte != 95 {
            guard let digit = digit(byte) else { throw .invalid }
            value = value * 16 + UInt32(digit)
        }
        return value * 255 / ((1 << (4 * bytes.count)) - 1)
    }

    private static func digit(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48...57: byte - 48
        case 65...70: byte - 55
        case 97...102: byte - 87
        default: nil
        }
    }

    private static func paletteIndex(_ raw: Bytes) throws(Failure) -> UInt8 {
        var text = raw
        let negative = text.first == 45
        if negative || text.first == 43 { text = text.dropFirst() }
        var base = 10
        if text.count > 2 && text.first == 48 {
            switch text[text.startIndex + 1] | 32 {
            case 98: base = 2
            case 111: base = 8
            case 120: base = 16
            default: break
            }
            if base != 10 { text = text.dropFirst(2) }
        }
        guard !text.isEmpty, text.first != 95, text.last != 95 else { throw .invalid }
        var result = 0
        for byte in text where byte != 95 {
            guard let digit = digit(byte), digit < base else { throw .invalid }
            result = result * base + Int(digit)
            guard result <= 255 && (!negative || result == 0) else { throw .overflow }
        }
        return UInt8(result)
    }

    /// XTerm rgbi accepts plain decimal fractions and validates all digits.
    /// Fifteen fractional digits are retained, matching the original precision.
    static func fraction(_ raw: Bytes) -> Double? {
        var text = raw
        let negative = text.first == 45
        if negative || text.first == 43 { text = text.dropFirst() }
        var whole: Double = 0
        var fraction: UInt64 = 0
        var scale: UInt64 = 1
        var point = false
        var sawDigit = false
        for byte in text {
            if byte == 46 && !point { point = true; continue }
            guard byte >= 48 && byte <= 57 else { return nil }
            sawDigit = true
            if !point {
                whole = whole * 10 + Double(byte - 48)
            } else if scale < 1_000_000_000_000_000 {
                fraction = fraction * 10 + UInt64(byte - 48)
                scale *= 10
            }
        }
        let magnitude = whole + Double(fraction) / Double(scale)
        guard sawDigit && magnitude <= 1 && (!negative || magnitude == 0) else { return nil }
        return negative ? -magnitude : magnitude
    }

    private static func trim(_ text: Bytes) -> Bytes {
        var first = text.startIndex
        var last = text.endIndex
        while first < last && (text[first] == 32 || text[first] == 9) { first += 1 }
        while first < last && (text[last - 1] == 32 || text[last - 1] == 9) { last -= 1 }
        return text[first..<last]
    }
}
