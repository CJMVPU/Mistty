// Mouse reporting modes and wire formats selected by DECSET.
nonisolated enum MouseTracking: UInt8 {
    case disabled, x10, normal, button, any
}

nonisolated enum MouseWireFormat: UInt8 {
    case x10, utf8, sgr, urxvt, sgrPixels
}

/// DECRQM uses distinct ANSI and DEC numbering spaces. The high bit is the ANSI
/// discriminator on the internal wire. Declaration order assigns bits to screen snapshots.
nonisolated enum TerminalMode: UInt16, CaseIterable {
    case disableKeyboard = 0x8002
    case insert = 0x8004
    case sendReceiveMode = 0x800c
    case linefeed = 0x8014
    case cursorKeys = 1
    case column132 = 3
    case slowScroll = 4
    case reverseColors = 5
    case origin = 6
    case wraparound = 7
    case autorepeat = 8
    case mouseEventX10 = 9
    case cursorBlinking = 12
    case cursorVisible = 25
    case enableMode3 = 40
    case reverseWrap = 45
    case altScreenLegacy = 47
    case keypadKeys = 66
    case backarrowKeyMode = 67
    case enableLeftAndRightMargin = 69
    case mouseEventNormal = 1000
    case mouseEventButton = 1002
    case mouseEventAny = 1003
    case focusEvent = 1004
    case mouseFormatUtf8 = 1005
    case mouseFormatSgr = 1006
    case mouseAlternateScroll = 1007
    case mouseFormatUrxvt = 1015
    case mouseFormatSgrPixels = 1016
    case ignoreKeypadWithNumlock = 1035
    case altEscPrefix = 1036
    case altSendsEscape = 1039
    case reverseWrapExtended = 1045
    case altScreen = 1047
    case saveCursor = 1048
    case altScreenSaveCursorClearEnter = 1049
    case bracketedPaste = 2004
    case synchronizedOutput = 2026
    case graphemeCluster = 2027
    case reportColorScheme = 2031
    case reportVisibility = 2033
    case inBandSizeReports = 2048
    case kittyPasteEvents = 5522

    var initiallySet: Bool {
        switch self {
        case .sendReceiveMode, .wraparound, .cursorVisible,
             .mouseAlternateScroll, .ignoreKeypadWithNumlock, .altEscPrefix: true
        default: false
        }
    }

    /// These modes also change screen, cursor, input, or presentation state.
    var defaultConfigurable: Bool {
        switch self {
        case .column132, .origin, .mouseEventX10,
             .cursorBlinking, .altScreenLegacy, .enableLeftAndRightMargin,
             .mouseEventNormal, .mouseEventButton, .mouseEventAny,
             .mouseFormatUtf8, .mouseFormatSgr, .mouseFormatUrxvt,
             .mouseFormatSgrPixels, .altScreen, .saveCursor,
             .altScreenSaveCursorClearEnter, .synchronizedOutput, .reportVisibility: false
        default: true
        }
    }

    static let initialBits = allCases.enumerated().reduce(UInt64(0)) { bits, entry in
        entry.element.initiallySet ? bits | (1 << entry.offset) : bits
    }

    private static let masks = Dictionary(uniqueKeysWithValues: allCases.enumerated().map {
        ($0.element, UInt64(1) << $0.offset)
    })

    var mask: UInt64 { Self.masks[self]! }

    static func lookup(number: UInt16, ansi: Bool) -> Self? {
        guard number < 0x8000 else { return nil }
        return Self(rawValue: number | (ansi ? 0x8000 : 0))
    }

    enum Status: UInt8, CaseIterable {
        case notRecognized, set, reset, permanentlySet, permanentlyReset
    }

    static func report(number: UInt16, ansi: Bool, values: UInt64, clipboardRead: Bool) -> Status {
        // DECECM is recognized but erase always uses the active background.
        if !ansi && number == 117 { return .permanentlyReset }
        guard let mode = lookup(number: number, ansi: ansi) else { return .notRecognized }
        if mode == .kittyPasteEvents && !clipboardRead { return .notRecognized }
        return values & mode.mask == 0 ? .reset : .set
    }
}

nonisolated struct TerminalModes {
    enum Update: UInt8, CaseIterable { case set, setDefault, save, restore, reset }
    enum Command: UInt8, CaseIterable { case setMode, resetMode, saveMode, restoreMode }

    /// The caller executes operations on screen storage, the window, or the PTY.
    enum Effect: UInt8, CaseIterable {
        case none, redrawColors, homeCursor, resetMargins, alternateLegacy, alternate, alternateSaveCursor
        case cursor, resizeToWindow, columns, linefeed, sizeReport, visibilityReport, focusReport, mouseShape, startSynchronizedOutput
    }

    var tracking: MouseTracking
    var wireFormat: MouseWireFormat
    var values: UInt64
    var saved: UInt64
    var defaults: UInt64

    /// XTSAVE retains one value per mode. A reset restores configured defaults
    /// for the current screen and factory defaults for the saved slots.
    mutating func update(_ action: Update, mask: UInt64, enabled: Bool) -> Bool {
        switch action {
        case .set, .setDefault:
            if enabled { values |= mask } else { values &= ~mask }
            if action == .setDefault { defaults = (defaults & ~mask) | (values & mask) }
        case .save:
            saved = (saved & ~mask) | (values & mask)
        case .restore:
            values = (values & ~mask) | (saved & mask)
        case .reset:
            values = defaults
            saved = TerminalMode.initialBits
            tracking = .disabled
            wireFormat = .x10
        }
        return values & mask != 0
    }
}

nonisolated extension TerminalModes {
    /// DECSET/DECRST trigger their effects even when the bit already had the
    /// requested value. Mouse protocols are last-command-wins, independently
    /// of the individual bits exposed by DECRQM.
    mutating func apply(_ mode: TerminalMode, mask: UInt64, enabled: Bool) -> Effect {
        _ = update(.set, mask: mask, enabled: enabled)
        switch mode {
        case .reverseColors: return .redrawColors
        case .origin: return .homeCursor
        case .enableLeftAndRightMargin: return enabled ? .none : .resetMargins
        case .altScreenLegacy: return .alternateLegacy
        case .altScreen: return .alternate
        case .altScreenSaveCursorClearEnter: return .alternateSaveCursor
        case .saveCursor: return .cursor
        case .enableMode3: return .resizeToWindow
        case .column132: return .columns
        case .linefeed: return .linefeed
        case .inBandSizeReports: return enabled ? .sizeReport : .none
        case .reportVisibility: return enabled ? .visibilityReport : .none
        case .focusEvent: return enabled ? .focusReport : .none
        case .mouseEventX10: tracking = enabled ? .x10 : .disabled
        case .mouseEventNormal: tracking = enabled ? .normal : .disabled
        case .mouseEventButton: tracking = enabled ? .button : .disabled
        case .mouseEventAny: tracking = enabled ? .any : .disabled
        case .mouseFormatUtf8: wireFormat = enabled ? .utf8 : .x10
            return .none
        case .mouseFormatSgr: wireFormat = enabled ? .sgr : .x10
            return .none
        case .mouseFormatUrxvt: wireFormat = enabled ? .urxvt : .x10
            return .none
        case .mouseFormatSgrPixels: wireFormat = enabled ? .sgrPixels : .x10
            return .none
        default: return .none
        }
        return .mouseShape
    }
}
