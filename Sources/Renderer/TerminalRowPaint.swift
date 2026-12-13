/// Resolves terminal presentation from palette-expanded SGR colors once for
/// each rebuilt row. Output colors go to both the Metal background plane and
/// the foreground glyph instances, including the cell's text decorations.
nonisolated enum TerminalRowPaint {
    private static func resolve(_ color: UInt32, foreground: UInt32, background: UInt32) -> UInt32 {
        switch color {
        case cellForeground: foreground
        case cellBackground: background
        default: color
        }
    }

    private static func powerline(_ scalar: UInt32) -> Bool {
        switch scalar {
        case 0xe0b0...0xe0c8, 0xe0ca, 0xe0cc...0xe0d2, 0xe0d4: true
        default: false
        }
    }

    /// Graphics retain their exact colors, including unassigned Powerline slots.
    private static func isGraphic(_ scalar: UInt32) -> Bool {
        switch scalar {
        case 0x2500...0x259f, 0xe0b0...0xe0d7, 0x1cc00...0x1cebf, 0x1fb00...0x1fbff: true
        default: false
        }
    }

    private static func placeGlyph(in cells: UnsafeMutableBufferPointer<RowPaintCell>, at x: Int, columns: Int) {
        let cell = cells[x]
        let symbol = TerminalSymbol.isSymbol(cell.codepoint)
        cells[x].symbol = symbol
        cells[x].no_min_contrast = isGraphic(cell.codepoint)
        cells[x].constraint_width = cell.grid_width
        guard symbol, cell.grid_width == 1, x + 1 < columns else { return }
        // Consecutive symbols stay aligned. A graphic separator may precede a wide icon.
        if x > 0 && cells[x - 1].symbol && !cells[x - 1].no_min_contrast { return }
        switch cells[x + 1].codepoint {
        case 0, 0x20, 0x2002: cells[x].constraint_width = 2
        default: break
        }
    }

    static func apply(cells: UnsafeMutableBufferPointer<RowPaintCell>, matches: UnsafeBufferPointer<RowPaintMatch>,
                      selectionFirst: Int, selectionLast: Int, config: RowPaintConfig, inspectPadding: Bool) -> RowPaintResult {
        let selection = RowPaintColors(foreground: config.selection.foreground == defaultColor ? config.defaults.background : config.selection.foreground,
                                      background: config.selection.background == defaultColor ? config.defaults.foreground : config.selection.background)
        let styledAlpha = config.background_opacity_cells ? UInt8(255 * config.background_opacity) : 255
        var result = RowPaintResult(decorations: 0, extend: inspectPadding)
        let visibleColumns = min(cells.count, Int(config.visible_columns))
        for x in cells.indices {
            placeGlyph(in: cells, at: x, columns: visibleColumns)
            let cell = cells[x]
            let baseBackground = cell.explicit_background ? cell.background : config.defaults.background
            if x < visibleColumns && !cell.preedit && !cell.invisible {
                if cell.drawnUnderline != 0 { result.decorations += 1 }
                if cell.overline { result.decorations += 1 }
                if cell.strike { result.decorations += 1 }
            }
            if result.extend && (!cell.explicit_background || baseBackground == config.defaults.background || powerline(cell.codepoint)) {
                result.extend = false
            }
            let column = cell.spacer_tail ? max(0, x - 1) : x
            let selected: RowPaintColors?
            if selectionFirst <= column && column <= selectionLast {
                selected = selection
            } else if let match = matches.first(where: { Int($0.first) <= column && column <= Int($0.last) }) {
                selected = match.current ? config.current_search : config.search
            } else {
                selected = nil
            }

            let foreground = cell.inverse ? baseBackground : cell.foreground
            let background = cell.inverse ? cell.foreground : baseBackground
            let alpha = cell.faint ? config.faint_alpha : 255
            if let selected {
                cells[x].foreground = resolve(selected.foreground, foreground: foreground, background: background) | UInt32(alpha) << 24
                cells[x].background = resolve(selected.background, foreground: foreground, background: background) | 0xff00_0000
            } else {
                // A full block supplies the background RGB for padding extension.
                // Its style still determines whether that background is painted.
                let bg = cell.codepoint == 0x2588 ? foreground : background
                let bgAlpha = cell.inverse ? 255 : (cell.explicit_background ? styledAlpha : 0)
                cells[x].foreground = foreground | UInt32(alpha) << 24
                cells[x].background = bg | UInt32(bgAlpha) << 24
            }
        }
        return result
    }
}

nonisolated extension RowPaintCell {
    var drawnUnderline: UInt8 {
        link ? (underline == 1 ? 2 : 1) : underline
    }
}

/// Unpublished input, search matches and shaped glyph requests for a single row.
nonisolated struct TerminalPaintScratch {
    private var cells = CellBuffer<RowPaintCell>()
    private var matches = CellBuffer<RowPaintMatch>()
    private var glyphs = CellBuffer<RowGlyph>()
    private var cellCount = 0
    private var matchCount = 0
    private var glyphCount = 0

    var view: RowWorkView {
        .init(cells: cells.data, matches: matches.data, glyphs: glyphs.data,
              cell_count: cellCount, match_count: matchCount, glyph_count: glyphCount)
    }

    mutating func begin(cells n: Int, matches m: Int, storage: TerminalCellRows) -> Bool {
        glyphCount = 0
        guard cells.reserve(n, memory: storage), matches.reserve(m, memory: storage) else { return false }
        cellCount = n
        matchCount = m
        return true
    }

    mutating func collect(_ run: ShapedRowRun, columns: Int, storage: TerminalCellRows) -> Bool {
        let input = UnsafeBufferPointer(start: run.cells, count: run.count)
        let row = UnsafeBufferPointer(start: cells.data, count: columns)
        func write(_ buffer: CellBuffer<RowGlyph>, offset: Int) -> Int {
            TerminalRowInstances.collect(input, offset: Int(run.offset), face: run.face, cells: row,
                                         into: .init(start: buffer.data.map { $0 + offset }, count: buffer.capacity - offset))
        }
        let count = write(glyphs, offset: glyphCount)
        let (end, overflow) = glyphCount.addingReportingOverflow(count)
        guard !overflow else { return false }
        if end > glyphs.capacity {
            guard glyphs.reserve(end, preserving: glyphCount, memory: storage) else { return false }
            let written = write(glyphs, offset: glyphCount)
            assert(written == count)
        }
        glyphCount = end
        return true
    }

    mutating func plan(columns: Int, decorations: Int, backgrounds: UnsafeMutableRawPointer, storage: TerminalCellRows) -> Bool {
        let (end, overflow) = glyphCount.addingReportingOverflow(decorations)
        guard !overflow, glyphs.reserve(end, preserving: glyphCount, memory: storage) else { return false }
        TerminalRowInstances.plan(cells: .init(start: cells.data, count: columns), glyphs: .init(start: glyphs.data, count: end),
                                  textCount: glyphCount, backgrounds: backgrounds)
        glyphCount = end
        return true
    }

    mutating func release(_ storage: TerminalCellRows) {
        cells.release(storage)
        matches.release(storage)
        glyphs.release(storage)
    }

}
