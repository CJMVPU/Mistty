import PlatformSupport

typealias RenderRGBA = ShaderUchar4
typealias CellRowFrame = CellUploadInput

private nonisolated extension UnsafeMutableRawPointer {
    var cellRows: TerminalCellRows { Unmanaged<TerminalCellRows>.fromOpaque(self).takeUnretainedValue() }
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
            marked = layoutTerminalPreedit(owner, batch.cursor_x, batch.columns - 1)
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
