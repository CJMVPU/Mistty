/// CPU layout of the per-instance attributes consumed by the cell text shader.
nonisolated struct TerminalGlyphInstance: Equatable {
    var atlasPosition: SIMD2<UInt32> = .zero
    var size: SIMD2<UInt32> = .zero
    var bearings: SIMD2<Int16> = .zero
    var grid: SIMD2<UInt16> = .zero
    var color: SIMD4<UInt8> = .zero
    var atlas: UInt8 = 0
    var flags: UInt8 = 0
    var reserved: UInt16 = 0
}

/// Both the font atlas and the GPU row see the same order. Expanding the
/// shaped prefix backwards keeps combining glyphs stable without another list.
nonisolated enum TerminalRowInstances {
    static func runVisible(_ cells: UnsafeBufferPointer<RowPaintCell>, offset: Int, width: Int) -> Bool {
        guard offset < cells.count else { return false }
        return cells[offset..<min(offset + width, cells.count)].contains { !$0.invisible && !$0.preedit }
    }

    /// Return the full accepted count so a cold row can grow its scratch once.
    /// The caller publishes the prefix only after it fits in the destination.
    static func collect(_ shaped: UnsafeBufferPointer<ShapedCell>, offset: Int, face: UInt16,
                        cells: UnsafeBufferPointer<RowPaintCell>, into output: UnsafeMutableBufferPointer<RowGlyph>) -> Int {
        var count = 0
        for glyph in shaped {
            let column = offset + Int(glyph.x)
            guard column < cells.count, !cells[column].invisible, !cells[column].preedit else { continue }
            if count < output.count {
                var request = RowGlyph()
                request.column = UInt16(column)
                request.face = face
                request.glyph = glyph.glyph_index
                request.dx = glyph.x_offset
                request.dy = glyph.y_offset
                output[count] = request
            }
            count += 1
        }
        return count
    }

    // 1...5 are the five SGR underline styles, followed by overline and strike.
    static func plan(cells: UnsafeBufferPointer<RowPaintCell>, glyphs: UnsafeMutableBufferPointer<RowGlyph>,
                     textCount: Int, backgrounds: UnsafeMutableRawPointer) {
        if textCount == glyphs.count {
            for x in cells.indices where !cells[x].preedit {
                backgrounds.storeBytes(of: cells[x].background, toByteOffset: x * 4, as: UInt32.self)
            }
            for index in glyphs.indices {
                glyphs[index].color = cells[Int(glyphs[index].column)].foreground
            }
            return
        }
        var source = textCount, destination = glyphs.count
        for x in cells.indices.reversed() {
            let cell = cells[x]
            guard !cell.preedit else { continue }
            backgrounds.storeBytes(of: cell.background, toByteOffset: x * 4, as: UInt32.self)
            guard !cell.invisible else { continue }

            func decoration(_ kind: UInt8, color: UInt32) {
                destination -= 1
                var command = RowGlyph()
                command.column = UInt16(x)
                command.decoration = kind
                command.color = color
                glyphs[destination] = command
            }

            if cell.strike { decoration(7, color: cell.foreground) }
            while source > 0 && glyphs[source - 1].column == UInt16(x) {
                source -= 1
                destination -= 1
                var command = glyphs[source]
                command.color = cell.foreground
                glyphs[destination] = command
            }
            if cell.overline { decoration(6, color: cell.foreground) }
            let underline = cell.drawnUnderline
            if underline != 0 {
                let color = cell.underline_color == TerminalRowPaint.defaultColor ? cell.foreground :
                    (cell.underline_color | (cell.foreground & 0xff00_0000))
                decoration(underline, color: color)
            }
        }
        precondition(source == 0 && destination == 0)
    }

    /// TerminalCore already clipped the marked suffix and calculated column prefixes.
    /// Borrow the row storage only after both atlas lookups, since a lookup may allocate.
    static func drawPreedit(_ layout: PreeditLayout, row: UInt16, color: UInt32, storage: PreeditDraw, rows: TerminalCellRows? = nil) {
        drawPreedit(layout, row: row, color: color, text: { scalar, glyph in
            storage.text!(storage.context, scalar, &glyph)
        }, line: { glyph in
            storage.underline!(storage.context, &glyph)
        }, append: { count in
            if let rows { return rows.append(count, row: Int(row)) }
            return storage.append!(storage.context, row, count)
        })
    }

    static func drawPreedit(_ layout: PreeditLayout, row: UInt16, color: UInt32,
                            text loadText: (UInt32, inout RowGlyph) -> Bool, line: (inout RowGlyph) -> Bool,
                            append: (Int) -> UnsafeMutableRawPointer?) {
        guard layout.count > 0, let cells = layout.cells else { return }
        let first = cells.pointee.column
        var underline: RowGlyph?
        for cell in UnsafeBufferPointer(start: cells, count: layout.count) {
            var text = RowGlyph()
            guard loadText(cell.codepoint, &text) else { continue }
            let column = layout.start + UInt16(cell.column - first)
            text.column = column
            text.color = color | 0xff00_0000
            text.atlas = 0
            if underline == nil {
                var sprite = RowGlyph()
                if line(&sprite) { underline = sprite }
            }
            let width = cell.wide && column < layout.end ? 2 : 1
            let count = 1 + (underline == nil ? 0 : width)
            guard let output = append(count) else { continue }
            let stride = MemoryLayout<TerminalGlyphInstance>.stride
            output.storeBytes(of: text.instance(at: row), as: TerminalGlyphInstance.self)
            if var line = underline {
                line.color = text.color
                for offset in 0..<width {
                    line.column = column + UInt16(offset)
                    output.storeBytes(of: line.instance(at: row), toByteOffset: (offset + 1) * stride, as: TerminalGlyphInstance.self)
                }
            }
        }
    }

    static func emit(_ glyphs: UnsafeBufferPointer<RowGlyph>, y: UInt16, into output: UnsafeMutableRawPointer) -> Int {
        var written = 0
        for glyph in glyphs where glyph.present {
            if glyph.decoration == 0 && (glyph.width == 0 || glyph.height == 0) { continue }
            output.storeBytes(of: glyph.instance(at: y), toByteOffset: written * MemoryLayout<TerminalGlyphInstance>.stride, as: TerminalGlyphInstance.self)
            written += 1
        }
        return written
    }
}

nonisolated extension RowGlyph {
    func instance(at row: UInt16) -> TerminalGlyphInstance {
        TerminalGlyphInstance(
            atlasPosition: SIMD2(atlas_x, atlas_y), size: SIMD2(width, height),
            bearings: SIMD2(Int16(bearing_x + Int32(dx)), Int16(bearing_y + Int32(dy))),
            grid: SIMD2(column, row), color: unsafeBitCast(color, to: SIMD4<UInt8>.self),
            atlas: atlas, flags: flags)
    }
}
