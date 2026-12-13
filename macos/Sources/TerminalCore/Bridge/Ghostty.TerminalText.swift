import GhosttyKit

typealias TerminalTextStorage = ghostty_terminal_text_s
typealias TerminalBufferHeap = ghostty_terminal_heap_s
typealias TerminalTabStorage = ghostty_terminal_tabs_s
typealias TerminalBuffers = ghostty_terminal_buffers_s
typealias TerminalStart = ghostty_terminal_start_s
typealias SessionGridDefaults = ghostty_terminal_grid_defaults_s
typealias SessionCellSize = ghostty_pixel_size_s

nonisolated extension ghostty_config_color_s {
    var terminalWord: UInt32 { UInt32(r) | UInt32(g) << 8 | UInt32(b) << 16 }
}

typealias OSCMetadata = ghostty_osc_metadata_s
