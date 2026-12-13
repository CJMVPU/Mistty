/// Fixed terminal replies are available to native callers and emitted into
/// the core's read-only data at build time. PTY writes can borrow them.
nonisolated enum TerminalFixedReport: CaseIterable {
    case focusGained, focusLost, colorDark, colorLight, visible, hidden
    case operatingStatus, primaryAttributes, primaryAttributesClipboard, secondaryAttributes

    var text: StaticString {
        switch self {
        case .focusGained: "\u{1b}[I"
        case .focusLost: "\u{1b}[O"
        case .colorDark: "\u{1b}[?997;1n"
        case .colorLight: "\u{1b}[?997;2n"
        case .visible: "\u{1b}[?999;1n"
        case .hidden: "\u{1b}[?999;2n"
        case .operatingStatus: "\u{1b}[0n"
        case .primaryAttributes: "\u{1b}[?62;22c"
        case .primaryAttributesClipboard: "\u{1b}[?62;22;52c"
        case .secondaryAttributes: "\u{1b}[>1;10;0c"
        }
    }

}

/// The high bit marks a DEC-private request in the stream action.
nonisolated enum TerminalDeviceStatus: UInt16, CaseIterable {
    case operatingStatus = 5, cursorPosition = 6
    case colorScheme = 0x83e4, visibility = 0x83e6
}
