/// The last non-off mode is retained on each screen. ISO protection also
/// applies to ordinary ED, EL and ECH after the writing attribute is turned off.
nonisolated enum TerminalCharacterProtection: UInt8 {
    case off, iso, dec

    func respects(_ selective: Bool) -> Bool { selective || self == .iso }

    func set(previous: UInt8, writing: UnsafeMutablePointer<UInt8>) -> UInt8 {
        writing.pointee = self == .off ? 0 : 1
        return self == .off ? previous : rawValue
    }
}

nonisolated protocol DisplayEraseScreen {
    func begin(full: Bool)
    func lastRowIsPrompt() -> Bool
    func scroll() -> Bool
    func eraseLine(left: Bool)
    func eraseRows(_ range: Range<UInt16>)
    func finish()
    func eraseHistory()
}

/// ED/DECSED operate on the active screen. Successful ED22 preserves the
/// scrolled contents. Failed ED22 starts a full ED2 with its own revision.
nonisolated enum TerminalDisplayErase: UInt8, CaseIterable {
    case below = 0, above, complete, scrollback
    case scrollComplete = 22

    func apply(to screen: some DisplayEraseScreen, cursorRow: UInt16, rows: UInt16, primary: Bool) -> Bool {
        screen.begin(full: self == .complete || self == .scrollComplete)
        switch self {
        case .scrollComplete:
            guard screen.scroll() else {
                return Self.complete.apply(to: screen, cursorRow: cursorRow, rows: rows, primary: primary)
            }
            screen.finish()
        case .complete:
            if primary && screen.lastRowIsPrompt() { _ = screen.scroll() }
            screen.eraseRows(0..<rows)
            screen.finish()
            return true
        case .below:
            screen.eraseLine(left: false)
            if cursorRow + 1 < rows { screen.eraseRows((cursorRow + 1)..<rows) }
        case .above:
            screen.eraseLine(left: true)
            if cursorRow > 0 { screen.eraseRows(0..<cursorRow) }
        case .scrollback:
            screen.eraseHistory()
        }
        return false
    }
}
