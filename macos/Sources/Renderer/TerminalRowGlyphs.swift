nonisolated extension RowGlyphLookup {
    func resolve(_ requests: UnsafeMutableBufferPointer<RowGlyph>, cells: UnsafePointer<RowPaintCell>) -> Int {
        resolve(requests, cells: cells, glyphs: .borrow(cache)) { key, column, decoration in
            load!(context, key, column, decoration)
        }
    }

    /// Resolve in paint order, since the first rasterization of a glyph fixes
    /// its atlas coordinates. Only misses release the read lock.
    func resolve(_ requests: UnsafeMutableBufferPointer<RowGlyph>, cells: UnsafePointer<RowPaintCell>, glyphs: TerminalGlyphCache,
                 miss: (RenderGlyphKey, UInt16, Bool) -> Bool) -> Int {
        var decorations = InlineArray<8, CachedGlyph?>(repeating: nil)
        var hits = 0
        for i in requests.indices {
            let request = requests[i]
            let kind = Int(request.decoration)
            let result: CachedGlyph
            if kind != 0, let sprite = decorations[kind] {
                result = sprite
            } else {
                let key: RenderGlyphKey
                if kind == 0 {
                    let cell = cells[Int(request.column)]
                    requests[i].flags = cell.no_min_contrast ? 1 : 0
                    key = .init(glyph: request.glyph, face: request.face, cell_width: cell.grid_width,
                                strength: strength, constraint: cell.constraint_width, thicken: thicken)
                } else {
                    key = .init(glyph: Self.decoration(kind).rawValue, face: sprite_face, cell_width: 1,
                                strength: 255, constraint: 1, thicken: false)
                }
                if let found = glyphs.find(key) {
                    hits += 1
                    result = found.pointee
                } else {
                    // The callback can grow or replace the buckets. Borrow the
                    // table again under the reacquired shared lock.
                    guard miss(key, request.column, kind != 0) else {
                        requests[i].present = false
                        continue
                    }
                    result = glyphs.find(key)!.pointee
                }
                if kind != 0 { decorations[kind] = result }
            }
            requests[i].atlas_x = result.atlas_x
            requests[i].atlas_y = result.atlas_y
            requests[i].width = result.width
            requests[i].height = result.height
            requests[i].bearing_x = result.offset_x
            requests[i].bearing_y = result.offset_y
            requests[i].atlas = result.color ? 1 : 0
            requests[i].present = true
        }
        return hits
    }

    private static func decoration(_ kind: Int) -> TerminalDecoration {
        switch kind {
        case 1: .underline
        case 2: .doubleUnderline
        case 3: .curly
        case 4: .dotted
        case 5: .dashed
        case 6: .overline
        case 7: .strike
        default: preconditionFailure("Invalid row decoration")
        }
    }
}
