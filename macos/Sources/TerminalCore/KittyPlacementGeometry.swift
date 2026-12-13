nonisolated extension KittyPlacementRecord {
    var sizing: KittyPlacementSizing {
        .init(source: .init(x: source_x, y: source_y, width: source_width, height: source_height),
              offset: .init(x: x_offset, y: y_offset), grid: .init(cols: columns, rows: rows))
    }
}

/// Kitty specifies source pixels, destination cells and a pixel offset inside
/// the first cell. All terminal and renderer consumers use the same sizing.
nonisolated enum KittyPlacementGeometry {
    private static func product(_ lhs: UInt32, _ rhs: UInt32) -> UInt32 {
        UInt32(clamping: UInt64(lhs) * UInt64(rhs))
    }

    private static func scaled(_ pixels: UInt32, _ numerator: UInt32, _ denominator: UInt32) -> UInt32 {
        guard denominator != 0 else { return 0 }
        return UInt32(clamping: (UInt64(pixels) * UInt64(numerator) + UInt64(denominator) / 2) / UInt64(denominator))
    }

    private static func cells(_ pixels: UInt32, _ cell: UInt32) -> UInt32 {
        pixels == 0 || cell == 0 ? 0 : (pixels - 1) / cell + 1
    }

    private static func source(_ request: KittyPixelRect, in image: KittyExtent) -> KittyPixelRect {
        let x = min(request.x, image.width)
        let y = min(request.y, image.height)
        return .init(x: x, y: y, width: min(request.width == 0 ? image.width : request.width, image.width - x),
                     height: min(request.height == 0 ? image.height : request.height, image.height - y))
    }

    private static func offset(_ value: UInt32, _ cell: UInt32) -> UInt32 {
        cell == 0 ? 0 : min(value, cell - 1)
    }

    static func layout(_ spec: KittyPlacementSizing, image: KittyExtent, cell: KittyExtent) -> KittyPlacementLayout {
        let rect = source(spec.source, in: image)
        let inset = KittyPixelOffset(x: offset(spec.offset.x, cell.width), y: offset(spec.offset.y, cell.height))
        var pixels = KittyExtent(width: rect.width, height: rect.height)
        var grid = spec.grid
        if grid.cols > 0 { pixels.width = product(grid.cols, cell.width) - inset.x }
        if grid.rows > 0 { pixels.height = product(grid.rows, cell.height) - inset.y }
        if grid.cols == 0 && grid.rows > 0 { pixels.width = scaled(pixels.height, rect.width, rect.height) }
        if grid.rows == 0 && grid.cols > 0 { pixels.height = scaled(pixels.width, rect.height, rect.width) }
        if grid.cols == 0 || grid.rows == 0 {
            grid.cols = cells(UInt32(clamping: UInt64(pixels.width) + UInt64(inset.x)), cell.width)
            grid.rows = cells(UInt32(clamping: UInt64(pixels.height) + UInt64(inset.y)), cell.height)
        }
        return .init(source: rect, offset: inset, pixels: pixels, grid: grid)
    }

    static func clip(
        _ spec: inout KittyPlacementSizing, image: KittyExtent, cell: KittyExtent, count: UInt32, span: UInt32, top: Bool
    ) -> Bool {
        guard count > 0, count < span else { return false }
        var rect = source(spec.source, in: image)
        guard rect.height > 0 else { return false }
        if spec.grid.rows > 0 || top {
            let cropped = spec.grid.rows > 0 ? UInt32(UInt64(rect.height) * UInt64(count) / UInt64(span)) : product(cell.height, count)
            guard cropped < rect.height else { return false }
            if top { rect.y += cropped }
            rect.height -= cropped
        } else {
            let visible = product(cell.height, span - count)
            let inset = offset(spec.offset.y, cell.height)
            guard visible > inset else { return false }
            rect.height = min(rect.height, visible - inset)
        }
        if spec.grid.rows > 0 { spec.grid.rows -= count }
        spec.source = rect
        return true
    }

    static func visible(_ grid: KittyCellGrid, in viewport: KittyViewport) -> Bool {
        grid.cols > 0 && grid.rows > 0 && Int32(exactly: viewport.x) != nil && Int32(exactly: viewport.y) != nil
            && viewport.x < viewport.columns && viewport.y < viewport.rows
            && viewport.x > -Int64(grid.cols) && viewport.y > -Int64(grid.rows)
    }

    static func cursorAfter(
        _ grid: KittyCellGrid, screen: KittyCellGrid, cursor: KittyPixelOffset, pinnedColumn: UInt32, margins: KittyMargins
    ) -> KittyCursorMove {
        let x = UInt64(pinnedColumn) + UInt64(grid.cols)
        let wraps = x >= screen.cols
        let requested = UInt64(grid.rows > 0 ? grid.rows - 1 : 0) + (wraps ? 1 : 0)
        let inside = cursor.x >= margins.left && cursor.x <= margins.right && cursor.y >= margins.top && cursor.y <= margins.bottom
        // Walk to the bottom of the scroll region, then scroll at most one
        // screen. The protocol permits far more rows than a screen can hold.
        let limit = UInt64(screen.rows) + UInt64(inside ? margins.bottom - cursor.y : 0)
        return .init(indexes: UInt32(clamping: min(requested, limit)), column: wraps ? 0 : UInt32(x))
    }

    /// One axis of a Unicode placeholder fragment. Padding belongs to the
    /// containing grid; trim it before choosing source texels for this run.
    private struct Axis {
        var source: Double
        var length: Double
        var inset: Double = 0
        var pixels: Double

        init(image: Double, cell: UInt32, grid: UInt32, index: UInt32, span: UInt32, padding: Double, scale: Double) {
            let margin = padding / scale
            let extent = image + 2 * margin
            source = extent * (Double(index) / Double(grid))
            length = extent * (Double(span) / Double(grid))
            pixels = Double(span) * Double(cell)
            if source < margin {
                let trim = margin - source
                source = 0
                length -= trim
                inset = trim * scale
                pixels -= inset
                if length > image {
                    length = image
                    pixels = image * scale
                }
            } else if source + length > extent - margin {
                source -= margin
                length = extent - margin - source - margin
                pixels = length * scale
            } else {
                source -= margin
            }
        }
    }

    static func virtual(
        _ requested: KittyCellGrid, fragment: KittyPixelRect, image: KittyExtent, cell: KittyExtent
    ) -> KittyPlacementLayout? {
        let cols = requested.cols == 0 ? cells(image.width, cell.width) : requested.cols
        let rows = requested.rows == 0 ? cells(image.height, cell.height) : requested.rows
        guard cols <= UInt16.max && rows <= UInt16.max else { return nil }
        var layout = KittyPlacementLayout()
        layout.grid = .init(cols: cols, rows: rows)
        guard cols > 0, rows > 0, cell.width > 0, cell.height > 0, image.width > 0, image.height > 0 else { return layout }
        let width = Double(image.width)
        let height = Double(image.height)
        let gridWidth = Double(cols) * Double(cell.width)
        let gridHeight = Double(rows) * Double(cell.height)
        let fitWidth = width * gridHeight > height * gridWidth
        let scale = fitWidth ? gridWidth / width : gridHeight / height
        let x = Axis(image: width, cell: cell.width, grid: cols, index: fragment.x, span: fragment.width,
                     padding: fitWidth ? 0 : (gridWidth - width * scale) / 2, scale: scale)
        let y = Axis(image: height, cell: cell.height, grid: rows, index: fragment.y, span: fragment.height,
                     padding: fitWidth ? (gridHeight - height * scale) / 2 : 0, scale: scale)
        guard x.length > 0 && y.length > 0 else { return layout }
        func rounded(_ value: Double) -> UInt32 { UInt32(min(max(0, value.rounded()), Double(UInt32.max))) }
        layout.source = .init(x: rounded(x.source), y: rounded(y.source), width: rounded(x.length), height: rounded(y.length))
        layout.offset = .init(x: rounded(x.inset), y: rounded(y.inset))
        layout.pixels = .init(width: rounded(x.pixels), height: rounded(y.pixels))
        return layout
    }
}
