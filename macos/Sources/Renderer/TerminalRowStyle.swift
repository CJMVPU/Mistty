/// The render snapshot uses the same packed cell and style records as TerminalCore.
/// Never inspect uninitialized style slots or marks belonging to plain cells.
nonisolated struct TerminalRowStyle {
    private typealias Flag = PageStyleKeys.Flag
    let word: UInt64
    let style: TerminalExportStyle
    private var tag: UInt64 { word & CellWord.contentTag }
    private var width: UInt64 { (word & CellWord.wide) >> 42 }
    private var scalar: UInt32 { tag < 2 ? UInt32((word >> CellWord.contentShift) & 0x1f_ffff) : 0 }

    init(_ source: RenderRowSource, column: Int) {
        word = source.words[column]
        style = CellWord.style(word) == 0 ? .init() : .init(source.styles + column * PageStyleKeys().valueBytes)
    }

    func runColumn(_ source: RenderRowSource, column: Int) -> RunColumn {
        let marks = tag == 1 ? source.marks[column] : RenderRowMarks()
        // These keys are compared only for equality. Background changes do not break a ligature.
        return .init(marks: marks.scalars, mark_count: marks.count, scalar: scalar, replacement: 0,
                     foreground: UInt32(style.foreground), underline: UInt32(style.underlineColor),
                     style_id: CellWord.style(word), style_flags: style.flags, face: 0,
                     spacer: width >= 2, plain: tag == 0, grapheme: tag == 1)
    }

    private func color(_ key: UInt64, palette: UnsafePointer<UInt32>, brighten: Bool = false) -> UInt32? {
        let value = UInt32(key >> 8)
        switch key & 255 {
        case 1: return palette[Int(brighten && value < 8 ? value + 8 : value)] & 0xff_ffff
        case 2: return value
        default: return nil
        }
    }

    private func background(_ raw: UInt64, palette: UnsafePointer<UInt32>) -> UInt32? {
        let payload = raw >> CellWord.contentShift
        switch raw & CellWord.contentTag {
        case 2: return palette[Int(payload & 255)] & 0xff_ffff
        case 3: return UInt32(payload & 0xff_ffff)
        default: return color(style.background, palette: palette)
        }
    }

    private func foreground(_ batch: CellBatch) -> UInt32 {
        let base = batch.paint.defaults.foreground
        let bold = style.flags & Flag.bold != 0 && batch.bold != TerminalRowPaint.defaultColor
        let resolved = color(style.foreground, palette: batch.palette, brighten: bold) ?? base
        if bold && batch.bold <= 0xff_ffff && style.foreground & 255 != 1 && resolved == base { return batch.bold }
        return resolved
    }

    func cell(_ batch: CellBatch, marked: Bool, link: Bool) -> RowPaintCell {
        let bg = background(word, palette: batch.palette)
        let flags = style.flags
        let underline = UInt8((flags & Flag.underline) >> 8)
        let linked = link && !marked && flags & Flag.invisible == 0
        let line = underline != 0 || linked ? color(style.underlineColor, palette: batch.palette) : nil
        return .init(foreground: foreground(batch), background: bg ?? 0, codepoint: scalar,
                     explicit_background: bg != nil, inverse: flags & Flag.inverse != 0, faint: flags & Flag.faint != 0,
                     spacer_tail: width == 2, underline_color: line ?? TerminalRowPaint.defaultColor,
                     underline: underline, link: linked, overline: flags & Flag.overline != 0,
                     strike: flags & Flag.strikethrough != 0, invisible: flags & Flag.invisible != 0,
                     preedit: marked, grid_width: width == 1 ? 2 : 1, constraint_width: 0, symbol: false, no_min_contrast: false)
    }

    func cursor(_ batch: CellBatch) -> CursorOverlay {
        var paint = batch.cursor
        paint.defaults = batch.paint.defaults
        paint.cell.foreground = foreground(batch)
        paint.cell.background = background(batch.cursor_word, palette: batch.palette) ?? paint.defaults.background
        paint.inverse = style.flags & Flag.inverse != 0
        paint.column = batch.cursor_x
        let width = (batch.cursor_word & CellWord.wide) >> 42
        paint.wide_cell = width == 1
        paint.spacer_tail = width == 2
        return paint.overlay
    }
}
