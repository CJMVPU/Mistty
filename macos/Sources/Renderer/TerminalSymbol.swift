nonisolated enum TerminalSymbol {
    /// Symbol blocks and Unicode private-use characters may borrow a blank column.
    static func isSymbol(_ scalar: UInt32) -> Bool {
        switch scalar {
        case 0x2190...0x21ff, 0x2460...0x24ff, 0x2600...0x27bf,
             0xe000...0xf8ff, 0x1f100...0x1f1ff, 0x1f300...0x1f64f, 0x1f680...0x1f6ff,
             0xf0000...0xffffd, 0x100000...0x10fffd: true
        default: false
        }
    }
}
