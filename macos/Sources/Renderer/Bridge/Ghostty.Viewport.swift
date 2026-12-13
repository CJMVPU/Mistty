import GhosttyKit

typealias FrameLink = ghostty_row_link_s
typealias FrameHighlight = ghostty_row_highlight_s
typealias FramePointer = ghostty_render_pointer_s
typealias FrameScrollJournal = ghostty_grid_scroll_s
typealias RenderRowMarks = ghostty_row_marks_s

nonisolated enum RenderCursorStyle {
    static let bar = UInt8(GHOSTTY_RENDER_CURSOR_BAR)
    static let underline = UInt8(GHOSTTY_RENDER_CURSOR_UNDERLINE)
    static let block = UInt8(GHOSTTY_RENDER_CURSOR_BLOCK)
    static let hollow = UInt8(GHOSTTY_RENDER_CURSOR_HOLLOW)
    static let lock = UInt8(GHOSTTY_RENDER_CURSOR_LOCK)
    static let hidden = UInt8(GHOSTTY_RENDER_CURSOR_HIDDEN)
}
