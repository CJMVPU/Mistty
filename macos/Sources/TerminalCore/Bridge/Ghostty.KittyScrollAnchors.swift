import GhosttyKit

typealias KittyScrollRegion = ghostty_kitty_scroll_region_s
typealias KittyScrollAnchor = ghostty_kitty_scroll_anchor_s

extension ghostty_kitty_anchor_action_e {
    nonisolated static var restore: Self { GHOSTTY_KITTY_ANCHOR_RESTORE }
    nonisolated static var remove: Self { GHOSTTY_KITTY_ANCHOR_REMOVE }
    nonisolated static var clipped: Self { GHOSTTY_KITTY_ANCHOR_CLIPPED }
}

typealias TerminalScrollImages = ghostty_terminal_scroll_images_s
