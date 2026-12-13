import GhosttyKit

nonisolated extension ghostty_metal_uniforms_s {
    init(style: ghostty_render_text_style_s) {
        self.init()
        cursor_pos = .init(x: .max, y: .max)
        bg_color = style.background
        min_contrast = style.min_contrast
        use_display_p3 = style.display_p3
        use_linear_blending = style.linear_blending
        use_linear_correction = style.linear_correction
    }

    mutating func project(_ geometry: ghostty_pane_geometry_s, columns: UInt16, rows: UInt16) {
        let p = geometry.padding
        let width = Int(geometry.screen.width), height = Int(geometry.screen.height)
        let horizontal = Int(p.left) + Int(p.right), vertical = Int(p.top) + Int(p.bottom)
        let unusedX = max(0, width - horizontal - Int(columns) * Int(geometry.cell.width))
        let unusedY = max(0, height - vertical - Int(rows) * Int(geometry.cell.height))
        grid_padding = .init(x: Float(p.top), y: Float(Int(p.right) + unusedX),
                             z: Float(Int(p.bottom) + unusedY), w: Float(p.left))
        screen_size = .init(x: Float(width), y: Float(height))
        let left = -Float(p.left), right = Float(max(0, width - horizontal) + Int(p.right))
        let top = -Float(p.top), bottom = Float(max(0, height - vertical) + Int(p.bottom))
        let w = right - left, h = top - bottom
        projection_matrix.columns = (.init(x: 2 / w, y: 0, z: 0, w: 0), .init(x: 0, y: 2 / h, z: 0, w: 0),
                                     .init(x: 0, y: 0, z: -1, w: 0),
                                     .init(x: -(right + left) / w, y: -(top + bottom) / h, z: 0, w: 1))
    }
}
