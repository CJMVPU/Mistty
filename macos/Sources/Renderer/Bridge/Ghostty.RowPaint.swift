import GhosttyKit

public typealias RowPaintCell = ghostty_row_paint_cell_s
public typealias RowPaintMatch = ghostty_row_paint_match_s
public typealias RowPaintResult = ghostty_row_paint_result_s
public typealias RowPaintConfig = ghostty_row_paint_config_s
typealias RowPaintColors = ghostty_row_paint_pair_s

nonisolated extension TerminalRowPaint {
    static let defaultColor = UInt32(GHOSTTY_ROW_DEFAULT)
    static let cellForeground = UInt32(GHOSTTY_ROW_CELL_FOREGROUND)
    static let cellBackground = UInt32(GHOSTTY_ROW_CELL_BACKGROUND)
}

public typealias RowGlyph = ghostty_row_glyph_s
typealias RowGlyphLookup = ghostty_row_glyph_lookup_s

typealias RowWorkView = ghostty_row_work_s
typealias ShapedRowRun = ghostty_row_shaped_run_s

typealias PreeditDraw = ghostty_preedit_draw_s

nonisolated func drawPreedit(_ layout: ghostty_preedit_layout_s, _ row: UInt16, _ color: UInt32, _ storage: UnsafePointer<PreeditDraw>) {
    TerminalRowInstances.drawPreedit(layout, row: row, color: color, storage: storage.pointee)
}

typealias CursorVisibility = ghostty_cursor_visibility_s
typealias CursorDecision = ghostty_cursor_decision_s
typealias CursorPaint = ghostty_cursor_paint_s
typealias CursorOverlay = ghostty_cursor_overlay_s
