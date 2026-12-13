import GhosttyKit

/// Main-thread layout shared by the view, font grid and terminal host. Workers
/// only receive copies through their existing mailboxes.
nonisolated extension ghostty_pane_layout_s {
    static func normalizedScale(_ scale: Double) -> Float {
        Float(min(max(1, scale.isNaN ? 1 : scale), Double(UInt16.max) / 72))
    }

    mutating func apply(_ defaults: ghostty_pane_defaults_s) {
        explicit_padding = defaults.padding
        balance = defaults.balance
        default_points = defaults.points
        window_columns = defaults.columns
        window_rows = defaults.rows
    }

    mutating func open(scale: Double, defaults: ghostty_pane_defaults_s) {
        apply(defaults)
        scale_x = Self.normalizedScale(scale)
        scale_y = scale_x
        let dpi = UInt16(clamping: Int(scale_x * 72))
        font = .init(points: defaults.points, xdpi: dpi, ydpi: dpi)
        geometry.screen = .init(width: 800, height: 600)
    }

    var initialWindowSize: ghostty_pixel_size_s? {
        let columns = window_columns, rows = window_rows
        guard columns > 0, rows > 0 else { return nil }
        let padding = geometry.padding
        func dimension(_ cells: UInt32, _ cell: UInt32, _ scale: Float, _ before: UInt32, _ after: UInt32) -> UInt32 {
            let pixels = (Float(UInt64(cells) * UInt64(cell)) / scale).rounded(.up)
            guard pixels < Float(UInt32.max) else { return .max }
            return UInt32(clamping: UInt64(pixels) + UInt64(before) + UInt64(after))
        }
        return .init(width: dimension(max(10, columns), geometry.cell.width, scale_x, padding.left, padding.right),
                     height: dimension(max(4, rows), geometry.cell.height, scale_y, padding.top, padding.bottom))
    }

    var grid: (columns: UInt16, rows: UInt16) { geometry.grid }

    mutating func layoutPadding() {
        func scaled(_ value: UInt32, by factor: Float) -> UInt32 {
            UInt32(clamping: Int(Float(value) * (factor * 72) / 72))
        }
        let explicit = ghostty_pane_padding_s(top: scaled(explicit_padding.top, by: scale_y),
                                            bottom: scaled(explicit_padding.bottom, by: scale_y),
                                            right: scaled(explicit_padding.right, by: scale_x),
                                            left: scaled(explicit_padding.left, by: scale_x))
        geometry.padding = explicit
        guard balance != 0 else { return }
        let grid = self.grid
        let horizontal = max(0, Int(geometry.screen.width) - Int(grid.columns) * Int(geometry.cell.width)) / 2
        let vertical = max(0, Int(geometry.screen.height) - Int(grid.rows) * Int(geometry.cell.height)) / 2
        let cap = (Int(explicit.left) + Int(explicit.right) + Int(geometry.cell.width)) / 2
        let top = balance == 1 ? min(cap, vertical) : vertical
        geometry.padding = .init(top: UInt32(top), bottom: UInt32(2 * vertical - top),
                                 right: UInt32(horizontal), left: UInt32(horizontal))
    }
}

nonisolated enum PaneZoom: UInt8 { case relative, absolute, reset, reload }

nonisolated extension ghostty_pane_geometry_s {
    var grid: (columns: UInt16, rows: UInt16) {
        func cells(_ pixels: UInt32, _ before: UInt32, _ after: UInt32, _ cell: UInt32) -> UInt16 {
            let available = max(0, Int(pixels) - Int(before) - Int(after))
            return UInt16(clamping: max(1, Int(Float(available) / Float(max(1, cell)))))
        }
        return (cells(screen.width, padding.left, padding.right, cell.width),
                cells(screen.height, padding.top, padding.bottom, cell.height))
    }
}
