import MisttyGPU

typealias RenderRGBA = ShaderUchar4

nonisolated struct CellRowSource {
    var glyphs: UnsafePointer<TerminalGlyphInstance>! = nil
    var len: Int = 0
}

nonisolated struct CellUploadInput {
    var rows: UnsafePointer<CellRowSource>! = nil
    var versions: UnsafePointer<UInt64>! = nil
    var backgrounds: UnsafePointer<UInt32>! = nil
    var cursor_before: UnsafePointer<TerminalGlyphInstance>! = nil
    var cursor_after: UnsafePointer<TerminalGlyphInstance>! = nil
    var row_count: Int = 0
    var columns: Int = 0
    var glyph_count: Int = 0
    var revision: UInt64 = 0
    var row_generation: UInt64 = 0
    var background_revision: UInt64 = 0
    var invalidate: Bool = false
}

/// A failed resize leaves the previous planes intact. A failed row keeps its
/// previous pixels and padding, while other rows can still commit this frame.
nonisolated extension TerminalCellRows {
    func rebuild(_ batch: CellBatch, draw: (Int, PreeditLayout?) -> Bool) -> Int8 {
        let extent = size
        let resized = extent.rows != batch.rows || extent.cols != batch.columns
        let uniforms = batch.uniforms!
        if resized {
            guard resize(rows: Int(batch.rows), columns: Int(batch.columns)) else { return -1 }
            uniforms.pointee.grid_size = .init(x: batch.columns, y: batch.rows)
        }
        let full = resized || batch.full
        if full { uniforms.pointee.padding_extend = batch.extend ? 0x0f : 0 }
        var marked: PreeditLayout?
        if let owner = batch.preedit, batch.columns > 0, batch.cursor_y < batch.rows,
           full || batch.dirty[Int(batch.cursor_y)] {
            marked = owner.layout(start: Int(batch.cursor_x), last: Int(batch.columns) - 1)
        }
        var complete = true
        for y in 0..<Int(batch.rows) where full || batch.dirty[y] {
            guard begin(y) else {
                batch.dirty[y] = true
                complete = false
                continue
            }
            let before = uniforms.pointee.padding_extend
            let commit = draw(y, y == batch.cursor_y ? marked : nil)
            finish(y, commit: commit)
            batch.dirty[y] = !commit
            if !commit {
                uniforms.pointee.padding_extend = before
                complete = false
            }
        }
        return complete ? 1 : 0
    }
}
