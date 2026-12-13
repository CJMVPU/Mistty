/// Physical keys used by the terminal, independent of the active keyboard layout.
nonisolated enum PhysicalKey: String, Sendable {
    // Writing System Keys
    case backquote
    case backslash
    case bracketLeft
    case bracketRight
    case comma
    case digit0
    case digit1
    case digit2
    case digit3
    case digit4
    case digit5
    case digit6
    case digit7
    case digit8
    case digit9
    case equal
    case intlBackslash
    case intlRo
    case intlYen
    case a
    case b
    case c
    case d
    case e
    case f
    case g
    case h
    case i
    case j
    case k
    case l
    case m
    case n
    case o
    case p
    case q
    case r
    case s
    case t
    case u
    case v
    case w
    case x
    case y
    case z
    case minus
    case period
    case quote
    case semicolon
    case slash

    // Functional Keys
    case altLeft
    case altRight
    case backspace
    case capsLock
    case contextMenu
    case controlLeft
    case controlRight
    case enter
    case metaLeft
    case metaRight
    case shiftLeft
    case shiftRight
    case space
    case tab
    case convert
    case kanaMode
    case nonConvert

    // Control Pad Section
    case delete
    case end
    case help
    case home
    case insert
    case pageDown
    case pageUp

    // Arrow Pad Section
    case arrowDown
    case arrowLeft
    case arrowRight
    case arrowUp

    // Numpad Section
    case numLock
    case numpad0
    case numpad1
    case numpad2
    case numpad3
    case numpad4
    case numpad5
    case numpad6
    case numpad7
    case numpad8
    case numpad9
    case numpadAdd
    case numpadBackspace
    case numpadClear
    case numpadClearEntry
    case numpadComma
    case numpadDecimal
    case numpadDivide
    case numpadEnter
    case numpadEqual
    case numpadMemoryAdd
    case numpadMemoryClear
    case numpadMemoryRecall
    case numpadMemoryStore
    case numpadMemorySubtract
    case numpadMultiply
    case numpadParenLeft
    case numpadParenRight
    case numpadSubtract
    case numpadSeparator
    case numpadUp
    case numpadDown
    case numpadRight
    case numpadLeft
    case numpadBegin
    case numpadHome
    case numpadEnd
    case numpadInsert
    case numpadDelete
    case numpadPageUp
    case numpadPageDown

    // Function Section
    case escape
    case f1
    case f2
    case f3
    case f4
    case f5
    case f6
    case f7
    case f8
    case f9
    case f10
    case f11
    case f12
    case f13
    case f14
    case f15
    case f16
    case f17
    case f18
    case f19
    case f20
    case f21
    case f22
    case f23
    case f24
    case f25
    case fn
    case fnLock
    case printScreen
    case scrollLock
    case pause

    // Media Keys
    case browserBack
    case browserFavorites
    case browserForward
    case browserHome
    case browserRefresh
    case browserSearch
    case browserStop
    case eject
    case launchApp1
    case launchApp2
    case launchMail
    case mediaPlayPause
    case mediaSelect
    case mediaStop
    case mediaTrackNext
    case mediaTrackPrevious
    case power
    case sleep
    case audioVolumeDown
    case audioVolumeMute
    case audioVolumeUp
    case wakeUp

    // Legacy, Non-standard, and Special Keys
    case copy
    case cut
    case paste

    // Terminal input IDs are contiguous from 1. Zero denotes an unidentified key.
    // The compatibility check protects the published order from accidental renumbering.
    private static let protocolKeys: [Self] = [
        .backquote, .backslash, .bracketLeft, .bracketRight, .comma, .digit0, .digit1, .digit2, .digit3,
        .digit4, .digit5, .digit6, .digit7, .digit8, .digit9, .equal, .intlBackslash, .intlRo, .intlYen, .a,
        .b, .c, .d, .e, .f, .g, .h, .i, .j, .k, .l, .m, .n, .o, .p, .q, .r, .s, .t, .u, .v, .w, .x, .y, .z,
        .minus, .period, .quote, .semicolon, .slash, .altLeft, .altRight, .backspace, .capsLock, .contextMenu,
        .controlLeft, .controlRight, .enter, .metaLeft, .metaRight, .shiftLeft, .shiftRight, .space, .tab,
        .convert, .kanaMode, .nonConvert, .delete, .end, .help, .home, .insert, .pageDown, .pageUp,
        .arrowDown, .arrowLeft, .arrowRight, .arrowUp, .numLock, .numpad0, .numpad1, .numpad2, .numpad3,
        .numpad4, .numpad5, .numpad6, .numpad7, .numpad8, .numpad9, .numpadAdd, .numpadBackspace,
        .numpadClear, .numpadClearEntry, .numpadComma, .numpadDecimal, .numpadDivide, .numpadEnter,
        .numpadEqual, .numpadMemoryAdd, .numpadMemoryClear, .numpadMemoryRecall, .numpadMemoryStore,
        .numpadMemorySubtract, .numpadMultiply, .numpadParenLeft, .numpadParenRight, .numpadSubtract,
        .numpadSeparator, .numpadUp, .numpadDown, .numpadRight, .numpadLeft, .numpadBegin, .numpadHome,
        .numpadEnd, .numpadInsert, .numpadDelete, .numpadPageUp, .numpadPageDown, .escape, .f1, .f2, .f3, .f4,
        .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12, .f13, .f14, .f15, .f16, .f17, .f18, .f19, .f20, .f21, .f22,
        .f23, .f24, .f25, .fn, .fnLock, .printScreen, .scrollLock, .pause, .browserBack, .browserFavorites,
        .browserForward, .browserHome, .browserRefresh, .browserSearch, .browserStop, .eject, .launchApp1,
        .launchApp2, .launchMail, .mediaPlayPause, .mediaSelect, .mediaStop, .mediaTrackNext,
        .mediaTrackPrevious, .power, .sleep, .audioVolumeDown, .audioVolumeMute, .audioVolumeUp, .wakeUp,
        .copy, .cut, .paste,
    ]
    private static let protocolIDs = Dictionary(
        uniqueKeysWithValues: protocolKeys.enumerated().map { ($0.element, UInt32($0.offset + 1)) })

    init?(protocolID: UInt32) {
        guard protocolID > 0, Int(protocolID) <= Self.protocolKeys.count else { return nil }
        self = Self.protocolKeys[Int(protocolID) - 1]
    }

    var protocolID: UInt32 { Self.protocolIDs[self]! }

    /// Names in configuration are snake_case. Letter keys use key_a...key_z
    /// to distinguish their physical location from a typed Unicode letter.
    static let bindingNames: [String: UInt32] = {
        var names = ["unidentified": UInt32(0)]
        for key in protocolKeys {
            let raw = key.rawValue
            let name: String
            if raw.count == 1 {
                name = "key_" + raw
            } else if raw.first == "f", raw.dropFirst().allSatisfy(\.isNumber) {
                name = raw
            } else {
                var bytes: [UInt8] = []
                var previousDigit = false
                for byte in raw.utf8 {
                    let upper = (65...90).contains(byte), digit = (48...57).contains(byte)
                    if !bytes.isEmpty && (upper || (digit && !previousDigit)) { bytes.append(95) }
                    bytes.append(upper ? byte + 32 : byte)
                    previousDigit = digit
                }
                name = String(validating: bytes, as: UTF8.self)!
            }
            names[name] = key.protocolID
        }
        return names
    }()

    // macOS virtual key codes, based on Chromium's DOM code data (BSD).
    // The reverse map also supplies layout translation for menus and scripted input.
    private static let hardwareKeys: [UInt16: Self] = [
        0x0000: .a,
        0x0001: .s,
        0x0002: .d,
        0x0003: .f,
        0x0004: .h,
        0x0005: .g,
        0x0006: .z,
        0x0007: .x,
        0x0008: .c,
        0x0009: .v,
        0x000a: .intlBackslash,
        0x000b: .b,
        0x000c: .q,
        0x000d: .w,
        0x000e: .e,
        0x000f: .r,
        0x0010: .y,
        0x0011: .t,
        0x0012: .digit1,
        0x0013: .digit2,
        0x0014: .digit3,
        0x0015: .digit4,
        0x0016: .digit6,
        0x0017: .digit5,
        0x0018: .equal,
        0x0019: .digit9,
        0x001a: .digit7,
        0x001b: .minus,
        0x001c: .digit8,
        0x001d: .digit0,
        0x001e: .bracketRight,
        0x001f: .o,
        0x0020: .u,
        0x0021: .bracketLeft,
        0x0022: .i,
        0x0023: .p,
        0x0024: .enter,
        0x0025: .l,
        0x0026: .j,
        0x0027: .quote,
        0x0028: .k,
        0x0029: .semicolon,
        0x002a: .backslash,
        0x002b: .comma,
        0x002c: .slash,
        0x002d: .n,
        0x002e: .m,
        0x002f: .period,
        0x0030: .tab,
        0x0031: .space,
        0x0032: .backquote,
        0x0033: .backspace,
        0x0035: .escape,
        0x0036: .metaRight,
        0x0037: .metaLeft,
        0x0038: .shiftLeft,
        0x0039: .capsLock,
        0x003a: .altLeft,
        0x003b: .controlLeft,
        0x003c: .shiftRight,
        0x003d: .altRight,
        0x003e: .controlRight,
        0x0040: .f17,
        0x0041: .numpadDecimal,
        0x0043: .numpadMultiply,
        0x0045: .numpadAdd,
        0x0047: .numLock,
        0x0048: .audioVolumeUp,
        0x0049: .audioVolumeDown,
        0x004a: .audioVolumeMute,
        0x004b: .numpadDivide,
        0x004c: .numpadEnter,
        0x004e: .numpadSubtract,
        0x004f: .f18,
        0x0050: .f19,
        0x0051: .numpadEqual,
        0x0052: .numpad0,
        0x0053: .numpad1,
        0x0054: .numpad2,
        0x0055: .numpad3,
        0x0056: .numpad4,
        0x0057: .numpad5,
        0x0058: .numpad6,
        0x0059: .numpad7,
        0x005a: .f20,
        0x005b: .numpad8,
        0x005c: .numpad9,
        0x005d: .intlYen,
        0x005e: .intlRo,
        0x005f: .numpadComma,
        0x0060: .f5,
        0x0061: .f6,
        0x0062: .f7,
        0x0063: .f3,
        0x0064: .f8,
        0x0065: .f9,
        0x0067: .f11,
        0x0069: .f13,
        0x006a: .f16,
        0x006b: .f14,
        0x006d: .f10,
        0x006e: .contextMenu,
        0x006f: .f12,
        0x0071: .f15,
        0x0072: .insert,
        0x0073: .home,
        0x0074: .pageUp,
        0x0075: .delete,
        0x0076: .f4,
        0x0077: .end,
        0x0078: .f2,
        0x0079: .pageDown,
        0x007a: .f1,
        0x007b: .arrowLeft,
        0x007c: .arrowRight,
        0x007d: .arrowDown,
        0x007e: .arrowUp,
    ]

    private static let hardwareCodes = Dictionary(
        uniqueKeysWithValues: hardwareKeys.map { ($0.value, $0.key) })

    init?(keyCode: UInt16) {
        guard let key = Self.hardwareKeys[keyCode] else { return nil }
        self = key
    }

    var keyCode: UInt16? { Self.hardwareCodes[self] }

    /// These layout/media keys can be displayed in AppKit or scripted, but the
    /// terminal has historically handled their text without a physical binding.
    var terminalBindingKey: Self? {
        switch self {
        case .intlBackslash, .intlRo, .intlYen, .numpadComma,
             .audioVolumeDown, .audioVolumeMute, .audioVolumeUp:
            nil
        default:
            self
        }
    }
}
