nonisolated extension ConfigColor {
    var terminalWord: UInt32 { UInt32(r) | UInt32(g) << 8 | UInt32(b) << 16 }
}
