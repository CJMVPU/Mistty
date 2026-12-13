nonisolated enum APCPhase {
    static let identify = UInt8(TerminalLimits.apcIdentify)
    static let ignore = UInt8(TerminalLimits.apcIgnore)
    static let kitty = UInt8(TerminalLimits.apcKitty)
    static let unknown = UInt8(TerminalLimits.apcUnknown)
}

typealias KittyDeleteRequest = KittyDeleteCommand

nonisolated enum KittyResult {
    static let ok = UInt8(TerminalLimits.kittyOk)
    static let invalidCharacter = UInt8(TerminalLimits.kittyInvalidCharacter)
    static let overflow = UInt8(TerminalLimits.kittyOverflow)
    static let invalidFormat = UInt8(TerminalLimits.kittyInvalidFormat)
    static let invalidData = UInt8(TerminalLimits.kittyInvalidData)
    static let outOfMemory = UInt8(TerminalLimits.kittyOutOfMemory)
}
