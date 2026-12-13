import Darwin

// The cursor and page entries use the same tagged colors and packed flags.
// Change detection reads only the active bytes of each color union.
nonisolated struct CursorRendition {
    let style: UnsafeMutableRawPointer
    let undo: UnsafeMutableRawPointer

    private func save() { undo.copyMemory(from: style, byteCount: PageStyleKeys().valueBytes) }

    private typealias Flag = PageStyleKeys.Flag
    private typealias Color = PageStyleKeys.Color
    private typealias ColorKind = PageStyleKeys.ColorKind

    private func setFlags(_ mask: UInt16, to bits: UInt16 = 0) -> Bool {
        let old = PageStyleKeys().flags(style)
        let new = (old & ~mask) | bits
        guard old != new else { return false }
        save()
        style.storeBytes(of: new, toByteOffset: PageStyleKeys.flagsOffset, as: UInt16.self)
        return true
    }

    private func setColor(_ color: Color, _ kind: ColorKind, _ payload: UInt32 = 0) -> Bool {
        let offset = color.rawValue
        let tag = style.load(fromByteOffset: offset + 4, as: UInt8.self)
        if tag == kind.rawValue {
            switch kind {
            case .none: return false
            case .palette:
                if style.load(fromByteOffset: offset, as: UInt8.self) == UInt8(truncatingIfNeeded: payload) { return false }
            case .rgb:
                if style.load(fromByteOffset: offset, as: UInt32.self) & 0xff_ffff == payload { return false }
            }
        }
        save()
        style.storeBytes(of: payload, toByteOffset: offset, as: UInt32.self)
        style.storeBytes(of: kind.rawValue, toByteOffset: offset + 4, as: UInt8.self)
        return true
    }

    func apply(_ word: UInt32) -> Bool {
        guard let operation = Rendition(rawValue: word & 255) else { return false }
        let payload = word >> 8
        switch operation {
        case .unknown: return false
        case .reset:
            guard !PageStyleKeys().isDefault(style) else { return false }
            save()
            memset(style, 0, PageStyleKeys().valueBytes)
            return true
        case .bold: return setFlags(Flag.bold, to: Flag.bold)
        case .resetBold: return setFlags(Flag.bold | Flag.faint)
        case .italic: return setFlags(Flag.italic, to: Flag.italic)
        case .resetItalic: return setFlags(Flag.italic)
        case .faint: return setFlags(Flag.faint, to: Flag.faint)
        case .underline: return setFlags(Flag.underline, to: UInt16(truncatingIfNeeded: payload) << 8)
        case .blink: return setFlags(Flag.blink, to: Flag.blink)
        case .resetBlink: return setFlags(Flag.blink)
        case .inverse: return setFlags(Flag.inverse, to: Flag.inverse)
        case .resetInverse: return setFlags(Flag.inverse)
        case .invisible: return setFlags(Flag.invisible, to: Flag.invisible)
        case .resetInvisible: return setFlags(Flag.invisible)
        case .strikethrough: return setFlags(Flag.strikethrough, to: Flag.strikethrough)
        case .resetStrikethrough: return setFlags(Flag.strikethrough)
        case .overline: return setFlags(Flag.overline, to: Flag.overline)
        case .resetOverline: return setFlags(Flag.overline)
        case .foregroundRGB: return setColor(.foreground, .rgb, payload)
        case .backgroundRGB: return setColor(.background, .rgb, payload)
        case .underlineColor: return setColor(.underline, .rgb, payload)
        case .foreground, .brightForeground, .indexedForeground: return setColor(.foreground, .palette, payload)
        case .background, .brightBackground, .indexedBackground: return setColor(.background, .palette, payload)
        case .indexedUnderlineColor: return setColor(.underline, .palette, payload)
        case .resetForeground: return setColor(.foreground, .none)
        case .resetBackground: return setColor(.background, .none)
        case .resetUnderlineColor: return setColor(.underline, .none)
        }
    }
}
