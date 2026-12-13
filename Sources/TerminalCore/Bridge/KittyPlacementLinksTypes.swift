nonisolated enum PlacementABI {
    static let depth = Int(TerminalLimits.placementDepth)
    static let root = UInt8(TerminalLimits.placementRoot)
    static let virtual = UInt8(TerminalLimits.placementVirtual)
    static let relative = UInt8(TerminalLimits.placementRelative)
    static let found = UInt8(TerminalLimits.parentFound)
    static let missingPlacement = UInt8(TerminalLimits.parentMissingPlacement)
    static let missingImage = UInt8(TerminalLimits.parentMissingImage)
    static let selfParent = UInt8(TerminalLimits.parentSelf)
    static let cycle = UInt8(TerminalLimits.parentCycle)
    static let tooDeep = UInt8(TerminalLimits.parentTooDeep)
    static let missingAncestor = UInt8(TerminalLimits.parentMissingAncestor)
}
