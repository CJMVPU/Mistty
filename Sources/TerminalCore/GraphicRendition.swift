// The low byte identifies the SGR attribute. The other bytes carry
// RGB, a palette index, an underline style, or the range of an unknown parameter.
nonisolated enum Rendition: UInt32 {
    case reset = 0, unknown, bold, resetBold, italic, resetItalic, faint
    case underline, underlineColor, indexedUnderlineColor, resetUnderlineColor
    case overline, resetOverline, blink, resetBlink, inverse, resetInverse
    case invisible, resetInvisible, strikethrough, resetStrikethrough
    case foregroundRGB, backgroundRGB, background, foreground, resetForeground, resetBackground
    case brightBackground, brightForeground, indexedBackground, indexedForeground

    func word(_ first: UInt16 = 0, _ second: UInt16 = 0, _ third: UInt16 = 0) -> UInt32 {
        rawValue | (UInt32(first & 255) << 8) | (UInt32(second & 255) << 16) | (UInt32(third & 255) << 24)
    }
}

private nonisolated struct RenditionParser {
    let params: UnsafeBufferPointer<UInt16>
    let separators: UInt32
    var index = 0

    func hasColon(after position: Int) -> Bool {
        separators & (1 &<< position) != 0
    }

    // The last field may have a trailing colon without a subsequent parameter.
    func endOfGroup(startingAt start: Int) -> Int {
        var last = start
        while last + 1 < params.count && hasColon(after: last) {
            last += 1
        }
        return last + 1
    }

    func unknown(from start: Int, to end: Int) -> UInt32 {
        Rendition.unknown.word(UInt16(start), UInt16(end - start))
    }

    @inline(__always)
    mutating func color(from start: Int, rgb: Rendition, indexed: Rendition) -> UInt32 {
        let remaining = params.count - start
        if remaining >= 3, params[start + 1] == 5 {
            index = start + 3
            return indexed.word(params[start + 2])
        }
        guard remaining >= 5, params[start + 1] == 2 else {
            return unknown(from: start, to: params.count)
        }

        if hasColon(after: start) {
            // ISO colon syntax allows an optional color-space identifier before RGB.
            index = endOfGroup(startingAt: start + 1)
            guard index - start == 5 || index - start == 6 else {
                return unknown(from: start, to: params.count)
            }
        } else {
            index = start + 5
        }
        return rgb.word(params[index - 3], params[index - 2], params[index - 1])
    }

    mutating func underline(from start: Int) -> UInt32 {
        guard hasColon(after: start) else { return Rendition.underline.word(1) }
        guard index < params.count else { return unknown(from: start, to: params.count) }
        if hasColon(after: index) {
            index = endOfGroup(startingAt: index)
            return unknown(from: start, to: params.count)
        }
        let style = params[index]
        index += 1
        return Rendition.underline.word(style <= 5 ? style : 1)
    }

    mutating func next() -> UInt32 {
        let start = index
        let code = params[start]
        index += 1
        if hasColon(after: start), code != 4, code != 38, code != 48, code != 58 {
            index = endOfGroup(startingAt: start)
            return unknown(from: start, to: index)
        }

        switch code {
        case 0: return Rendition.reset.rawValue
        case 1: return Rendition.bold.rawValue
        case 2: return Rendition.faint.rawValue
        case 3: return Rendition.italic.rawValue
        case 4: return underline(from: start)
        case 5, 6: return Rendition.blink.rawValue
        case 7: return Rendition.inverse.rawValue
        case 8: return Rendition.invisible.rawValue
        case 9: return Rendition.strikethrough.rawValue
        case 21: return Rendition.underline.word(2)
        case 22: return Rendition.resetBold.rawValue
        case 23: return Rendition.resetItalic.rawValue
        case 24: return Rendition.underline.word(0)
        case 25: return Rendition.resetBlink.rawValue
        case 27: return Rendition.resetInverse.rawValue
        case 28: return Rendition.resetInvisible.rawValue
        case 29: return Rendition.resetStrikethrough.rawValue
        case 30...37: return Rendition.foreground.word(code - 30)
        case 38: return color(from: start, rgb: .foregroundRGB, indexed: .indexedForeground)
        case 39: return Rendition.resetForeground.rawValue
        case 40...47: return Rendition.background.word(code - 40)
        case 48: return color(from: start, rgb: .backgroundRGB, indexed: .indexedBackground)
        case 49: return Rendition.resetBackground.rawValue
        case 53: return Rendition.overline.rawValue
        case 55: return Rendition.resetOverline.rawValue
        case 58: return color(from: start, rgb: .underlineColor, indexed: .indexedUnderlineColor)
        case 59: return Rendition.resetUnderlineColor.rawValue
        case 90...97: return Rendition.brightForeground.word(code - 82)
        case 100...107: return Rendition.brightBackground.word(code - 92)
        default: return unknown(from: start, to: params.count)
        }
    }
}

/// Decode one CSI m into the caller's buffer of max(1, count) words. The CSI
/// parser bounds count to 24. Bit i in separators denotes a colon after field i.
public nonisolated func parseGraphicRendition(
    _ params: UnsafePointer<UInt16>,
    _ count: Int,
    _ separators: UInt32,
    _ output: UnsafeMutablePointer<UInt32>
) -> Int {
    if count == 0 || (count == 1 && separators == 0 && params[0] == 0) {
        output[0] = Rendition.reset.rawValue
        return 1
    }
    return parseRenditionFields(.init(start: params, count: count), separators: separators, output: output)
}

// Keep the common standalone reset out of the multi-field parsing loop.
@inline(never)
private nonisolated func parseRenditionFields(
    _ params: UnsafeBufferPointer<UInt16>,
    separators: UInt32,
    output: UnsafeMutablePointer<UInt32>
) -> Int {
    var parser = RenditionParser(params: params, separators: separators)
    var written = 0
    while parser.index < params.count {
        output[written] = parser.next()
        written += 1
    }
    return written
}
