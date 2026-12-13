import GhosttyKit

typealias KittyPlacementKey = ghostty_placement_key_s
typealias KittyPlacementOffset = ghostty_placement_offset_s
typealias KittyParentRequest = ghostty_parent_request_s

nonisolated enum PlacementABI {
    static let depth = Int(GHOSTTY_PLACEMENT_DEPTH)
    static let root = UInt8(GHOSTTY_PLACEMENT_ROOT)
    static let virtual = UInt8(GHOSTTY_PLACEMENT_VIRTUAL)
    static let relative = UInt8(GHOSTTY_PLACEMENT_RELATIVE)
    static let found = UInt8(GHOSTTY_PARENT_FOUND)
    static let missingPlacement = UInt8(GHOSTTY_PARENT_MISSING_PLACEMENT)
    static let missingImage = UInt8(GHOSTTY_PARENT_MISSING_IMAGE)
    static let selfParent = UInt8(GHOSTTY_PARENT_SELF)
    static let cycle = UInt8(GHOSTTY_PARENT_CYCLE)
    static let tooDeep = UInt8(GHOSTTY_PARENT_TOO_DEEP)
    static let missingAncestor = UInt8(GHOSTTY_PARENT_MISSING_ANCESTOR)
}
