// DECSC keeps the actual rendition, charset and pen flags. Page-local IDs
// and hyperlink ownership belong to the active screen cursor.
nonisolated extension SavedCursorRegister {
    init(cursor: ActiveCursorStorage, charset: UInt16, modes: TerminalModeStorage) {
        self.init()
        style = cursor.style
        x = cursor.x
        y = cursor.y
        self.charset = charset
        protected_cell = cursor.protected_cell != 0
        pending_wrap = cursor.pending_wrap != 0
        origin = modes.values & TerminalMode.origin.mask != 0
    }

    static var initial: Self {
        var register = Self()
        register.charset = ScreenCharset.initial
        return register
    }

    func restore(_ active: ActiveScreenCursor, charset liveCharset: UnsafeMutablePointer<UInt16>,
                 modes: UnsafeMutablePointer<TerminalModeStorage>, geometry: TerminalGeometry) {
        let cursor = active.cursor
        cursor.pointee.style = style
        // Binding may replace the page. The stable cursor and registered pin
        // remain valid for the following absolute move.
        active.bindStyle(.restoring)
        liveCharset.pointee = charset
        modes.pointee.setModeBit(.origin, to: origin)
        cursor.pointee.pending_wrap = pending_wrap ? 1 : 0
        cursor.pointee.protected_cell = protected_cell ? 1 : 0
        active.position(x: min(x, geometry.cols - 1), y: min(y, geometry.rows - 1))
    }
}

nonisolated extension TerminalModeStorage {
    fileprivate mutating func setModeBit(_ mode: TerminalMode, to enabled: Bool) {
        if enabled { values |= mode.mask } else { values &= ~mode.mask }
    }
}

nonisolated enum CursorShape: UInt8 {
    case bar, block, underline, hollowBlock

    func control(blinking: Bool) -> UInt8 {
        let steady: UInt8 = switch self {
        case .block, .hollowBlock: 2
        case .underline: 4
        case .bar: 6
        }
        return blinking ? steady - 1 : steady
    }
}

nonisolated extension CursorPreferences {
    enum Action: UInt8 { case select, configureShape, configureBlink }

    mutating func update(_ action: Action, value: UInt8, cursor: UnsafeMutablePointer<ActiveCursorStorage>,
                         modes: UnsafeMutablePointer<TerminalModeStorage>) {
        var selection: UInt8 = 0
        switch action {
        case .select:
            is_default = value == 0
            selection = value
        case .configureShape:
            default_style = value
            guard is_default else { return }
        case .configureBlink:
            default_blink = value
            guard is_default else { return }
        }

        let shape: CursorShape
        switch selection {
        case 0: shape = CursorShape(rawValue: default_style)!
        case 1, 2: shape = .block
        case 3, 4: shape = .underline
        case 5, 6: shape = .bar
        default: preconditionFailure("Invalid DECSCUSR parameter")
        }
        cursor.pointee.cursor_style = shape.rawValue
        modes.pointee.setModeBit(.cursorBlinking, to: selection == 0 ? default_blink != 0 : selection % 2 == 1)
    }
}
