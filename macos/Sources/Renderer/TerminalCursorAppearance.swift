/// IME and password prompts override the terminal's cursor visibility mode.
/// A blink timer is needed only when its phase can change this decision.
nonisolated extension CursorVisibility {
    var decision: CursorDecision {
        guard in_viewport else { return .init(style: RenderCursorStyle.hidden, needs_blink: false) }
        if preedit { return .init(style: RenderCursorStyle.block, needs_blink: false) }
        if password { return .init(style: RenderCursorStyle.lock, needs_blink: false) }
        guard visible else { return .init(style: RenderCursorStyle.hidden, needs_blink: false) }
        guard focused else { return .init(style: RenderCursorStyle.hollow, needs_blink: false) }
        return .init(style: blinking && !blink_phase ? RenderCursorStyle.hidden : style, needs_blink: blinking)
    }
}

nonisolated extension CursorPaint {
    var overlay: CursorOverlay {
        func resolve(_ color: UInt32, fallback: UInt32) -> UInt32 {
            switch color {
            case TerminalRowPaint.defaultColor: return fallback
            case TerminalRowPaint.cellForeground: return inverse ? cell.background : cell.foreground
            case TerminalRowPaint.cellBackground: return inverse ? cell.foreground : cell.background
            default: return color
            }
        }
        let body = override_color == TerminalRowPaint.defaultColor ? resolve(color, fallback: defaults.foreground) : override_color
        let alpha = focused ? UInt32((255 * opacity).rounded(.up)) : 255
        let previous = column == 0 ? 0 : column - 1
        // The glyph follows the viewport's wide-cell observation. Text recoloring
        // uses the cell width in the terminal snapshot, including a spacer tail.
        return .init(glyph_color: body | alpha << 24, text_color: resolve(text, fallback: defaults.background) | 0xff00_0000,
                     glyph_column: viewport_tail ? previous : column, text_column: spacer_tail ? previous : column,
                     glyph_width: wide_cell || viewport_tail ? 2 : 1, wide_text: wide_cell || spacer_tail)
    }
}
