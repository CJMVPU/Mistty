import CoreText

/// One shaping session per pane, confined to the update gate. The frame owns
/// no terminal data. Unchanged rows continue to reference their committed planes.
nonisolated final class TerminalRowComposer {
    private var session: CoreTextShapingSession

    init(service: CoreTextReleaseQueue, features: [OpenTypeFeature]) {
        session = CoreTextShapingSession(service: service, features: features)
    }

    func rebuild(_ rows: TerminalCellRows, batch: CellBatch) -> Int8 {
        let raster = TerminalFontRaster(batch)
        defer {
            let start = raster.now
            session.releases.endFrame()
            raster.trace?.emit("cf_release_enqueue", raster.now - start, 0, 0)
            raster.record()
        }
        let decision = batch.visibility.decision
        batch.blink_needed.pointee = decision.needs_blink
        var links = Set<UInt64>()
        for point in UnsafeBufferPointer(start: batch.links, count: batch.link_count) {
            links.insert(UInt64(point.y) << 16 | UInt64(point.x))
        }
        let result = rows.rebuild(batch) { y, marked in
            guard self.compose(rows, raster: raster, y: y, marked: marked, links: links) else { return false }
            if let marked { self.preedit(rows, layout: marked, raster: raster) }
            return true
        }
        if result >= 0 { cursor(rows, style: decision.style, raster: raster) }
        return result
    }

    private func compose(_ rows: TerminalCellRows, raster: TerminalFontRaster, y: Int,
                         marked: PreeditLayout?, links: Set<UInt64>) -> Bool {
        let batch = raster.batch
        let source = batch.source[y]
        let visible = min(Int(batch.columns), source.count)
        let edge = batch.inspect_edges && (y == 0 || y + 1 == Int(batch.rows))
        let count = edge ? source.count : visible
        guard rows.paint.begin(cells: count, matches: source.match_count, storage: rows) else { return false }
        let work = rows.paint.view
        for i in 0..<source.match_count {
            let match = source.highlights[i]
            work.matches[i] = .init(first: match.first, last: match.last, current: match.tag == 1)
        }
        let end = source.count == 0 ? 0 : CellWord.contentEnd(source.words, count: source.count)
        let buffers = session.row.prepare(columns: end)
        if end > 0 && buffers == nil { return false }
        var capacity = 0
        for x in 0..<max(count, end) {
            let style = TerminalRowStyle(source, column: x)
            if x < count {
                let composing = marked.map { x >= $0.start && x <= $0.end } ?? false
                let link = x < visible && !links.isEmpty && links.contains(UInt64(y) << 16 | UInt64(x))
                work.cells[x] = style.cell(batch, marked: composing, link: link)
            }
            if x < end {
                let column = style.runColumn(source, column: x)
                buffers!.columns[x] = column
                if !column.spacer { capacity += 1 + column.mark_count }
            }
        }
        var config = batch.paint
        config.visible_columns = UInt32(visible)
        let paint = TerminalRowPaint.apply(cells: .init(start: work.cells, count: count),
                                            matches: .init(start: work.matches, count: source.match_count),
                                            selectionFirst: Int(source.first), selectionLast: Int(source.last),
                                            config: config, inspectPadding: edge && !source.prompt)
        if edge {
            let bit: UInt8 = y == 0 ? 4 : 8
            if paint.extend { batch.uniforms.pointee.padding_extend |= bit } else { batch.uniforms.pointee.padding_extend &= ~bit }
        }
        if let buffers {
            let cursor = batch.break_cursor && y == batch.cursor_y ? Int(batch.cursor_x) : -1
            guard let scalars = session.row.prepare(scalars: max(1, capacity)) else { return false }
            let row = CoreTextRunPlanner.Row(columns: .init(start: buffers.columns, count: end),
                                             selectionStart: Int(source.first), selectionEnd: Int(source.last), cursor: cursor,
                                             spans: buffers.spans, scalars: scalars)
            guard shape(rows, plan: row, visible: visible, raster: raster) else { return false }
        }
        guard let colors = rows.background(y),
              rows.paint.plan(columns: visible, decorations: paint.decorations, backgrounds: colors, storage: rows) else { return false }
        let planned = rows.paint.view
        raster.resolve(planned)
        return rows.emit(.init(start: planned.glyphs, count: planned.glyph_count), row: y)
    }

    private func shape(_ rows: TerminalCellRows, plan: CoreTextRunPlanner.Row, visible: Int, raster: TerminalFontRaster) -> Bool {
        let count = raster.plan(plan)
        guard count >= 0 else { return false }
        let cells = UnsafeBufferPointer(start: rows.paint.view.cells, count: visible)
        for index in 0..<count {
            let span = plan.spans[index]
            if span.offset >= visible { break }
            guard TerminalRowInstances.runVisible(cells, offset: Int(span.offset), width: Int(span.columns)) else { continue }
            let units = UnsafePointer(plan.scalars + span.first_scalar)
            // Relative clusters, extent and face identify a run within this grid.
            var hash = Hasher()
            hash.combine(bytes: .init(start: units, count: span.scalar_count * MemoryLayout<ShapingUnit>.stride))
            hash.combine(span.columns)
            hash.combine(span.face)
            let key = UInt64(bitPattern: Int64(hash.finalize()))
            var output = ShapingResult()
            let start = raster.now
            if raster.trace != nil { raster.shapes += 1 }
            if !session.cached(grid: raster.id, key: key, result: &output) {
                var run = ShapingRun(hash: key, attributes: nil, units: units, count: span.scalar_count)
                if span.face != TerminalFontRaster.sprite {
                    guard let attrs = session.fonts.attributes(grid: raster.id, slot: span.face, releases: session.releases, load: {
                        raster.font(span.face).map { ($0, false) }
                    }) else { return false }
                    run.attributes = UnsafeRawPointer(Unmanaged.passUnretained(attrs).toOpaque())
                }
                guard session.shapeMiss(run, result: &output) else { return false }
                if raster.trace != nil { raster.uncached += 1; raster.shaping += raster.now - start }
            }
            if output.count == 0 { continue }
            let shaped = ShapedRowRun(cells: output.cells, count: output.count, offset: span.offset, face: span.face)
            guard rows.paint.collect(shaped, columns: visible, storage: rows) else { return false }
        }
        return true
    }

    private func preedit(_ rows: TerminalCellRows, layout: PreeditLayout, raster: TerminalFontRaster) {
        let batch = raster.batch
        TerminalRowInstances.drawPreedit(layout, row: batch.cursor_y, color: batch.paint.defaults.foreground, text: { scalar, glyph in
            guard let text = raster.character(scalar, width: 0, preedit: true) else { return false }
            glyph.assign(text)
            return true
        }, line: { glyph in
            guard let underline = raster.decoration(.underline, width: 1) else { return false }
            glyph.assign(underline)
            return true
        }, append: { rows.append($0, row: Int(batch.cursor_y)) })
    }

    private func cursor(_ rows: TerminalCellRows, style: UInt8, raster: TerminalFontRaster) {
        let batch = raster.batch
        let uniforms = batch.uniforms!
        rows.setCursor(nil, style: RenderCursorStyle.hidden)
        uniforms.pointee.cursor_pos = .init(x: .max, y: .max)
        guard style != RenderCursorStyle.hidden, batch.preedit == nil, batch.cursor_y < batch.rows else { return }
        let source = batch.source[Int(batch.cursor_y)]
        guard batch.cursor_x < source.count else { return }
        let overlay = TerminalRowStyle(source, column: Int(batch.cursor_x)).cursor(batch)
        if style == RenderCursorStyle.block {
            uniforms.pointee.cursor_pos = .init(x: overlay.text_column, y: batch.cursor_y)
            uniforms.pointee.cursor_wide = overlay.wide_text
            uniforms.pointee.cursor_color = unsafeBitCast(overlay.text_color, to: RenderRGBA.self)
        }
        let result: CachedGlyph?
        switch style {
        case RenderCursorStyle.block: result = raster.decoration(.block, width: overlay.glyph_width)
        case RenderCursorStyle.hollow: result = raster.decoration(.hollow, width: overlay.glyph_width)
        case RenderCursorStyle.bar: result = raster.decoration(.bar, width: overlay.glyph_width)
        case RenderCursorStyle.underline: result = raster.decoration(.cursorUnderline, width: overlay.glyph_width)
        case RenderCursorStyle.lock: result = raster.character(0xf023, width: overlay.glyph_width, preedit: false)
        default: return
        }
        guard let result else { return }
        var glyph = RowGlyph()
        glyph.assign(result)
        glyph.flags = 2
        glyph.column = overlay.glyph_column
        glyph.color = overlay.glyph_color
        var vertex = glyph.instance(at: batch.cursor_y)
        rows.setCursor(&vertex, style: style)
    }
}

private nonisolated extension RowGlyph {
    mutating func assign(_ value: CachedGlyph) {
        atlas_x = value.atlas_x
        atlas_y = value.atlas_y
        width = value.width
        height = value.height
        bearing_x = value.offset_x
        bearing_y = value.offset_y
        present = true
    }
}
