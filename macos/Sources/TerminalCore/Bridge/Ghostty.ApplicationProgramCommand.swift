import GhosttyKit

typealias APCStorage = ghostty_apc_state_s
typealias APCResize = ghostty_apc_resize_fn
typealias APCUnknown = ghostty_apc_unknown_s

nonisolated enum APCPhase {
    static let identify = UInt8(GHOSTTY_APC_IDENTIFY)
    static let ignore = UInt8(GHOSTTY_APC_IGNORE)
    static let kitty = UInt8(GHOSTTY_APC_KITTY)
    static let unknown = UInt8(GHOSTTY_APC_UNKNOWN)
}

typealias KittyStorage = ghostty_kitty_command_s
typealias KittyTransmission = ghostty_kitty_transmission_s
typealias KittyDisplay = ghostty_kitty_display_s
typealias KittyDeleteRequest = ghostty_kitty_delete_s
typealias KittyParameters = ghostty_kitty_parameters_u
typealias KittyFields = ghostty_kitty_fields_s
typealias KittyDecode = ghostty_kitty_decode_fn
typealias KittyPayload = ghostty_kitty_payload_s

nonisolated enum KittyResult {
    static let ok = UInt8(GHOSTTY_KITTY_OK)
    static let invalidCharacter = UInt8(GHOSTTY_KITTY_INVALID_CHARACTER)
    static let overflow = UInt8(GHOSTTY_KITTY_OVERFLOW)
    static let invalidFormat = UInt8(GHOSTTY_KITTY_INVALID_FORMAT)
    static let invalidData = UInt8(GHOSTTY_KITTY_INVALID_DATA)
    static let outOfMemory = UInt8(GHOSTTY_KITTY_OUT_OF_MEMORY)
}

typealias KittyReplyFields = ghostty_kitty_reply_fields_s
