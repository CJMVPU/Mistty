import CoreGraphics

/// Coordinates are relative to the bottom-left of the cell. Members of an
/// icon group share one transform, including when their individual ink differs.
nonisolated struct TerminalGlyphLayout {
    enum Sizing { case none, fit, cover, fitCoverOne, stretch }
    enum Alignment { case none, start, end, center, centerOne }
    enum Height { case cell, icon }
    enum Source: UInt8 { case natural, text, symbol, emoji }

    var size: Sizing = .none
    var height: Height = .cell
    var maximumColumns = 2
    var horizontal: Alignment = .none
    var vertical: Alignment = .none
    var relativeWidth = 1.0
    var relativeHeight = 1.0
    var relativeX = 0.0
    var relativeY = 0.0
    var left = 0.0
    var right = 0.0
    var top = 0.0
    var bottom = 0.0
    var maximumAspect: Double?

    static func rule(scalar: UInt32, source: UInt8) -> Self? {
        switch Source(rawValue: source)! {
        case .natural: return nil
        case .emoji: return Self(size: .cover, horizontal: .center, vertical: .center, left: 0.025, right: 0.025)
        case .text: return nerdFontRule(scalar)
        case .symbol: return nerdFontRule(scalar) ?? Self(size: .fit)
        }
    }

    func place(_ ink: CGRect, in grid: FontCellMetrics, columns: Int) -> CGRect {
        var rule = self
        var metrics = grid
        if size == .stretch {
            // Powerline and other joining glyphs follow the physical grid.
            metrics.face_width = Double(grid.cell_width)
            metrics.face_height = Double(grid.cell_height)
            metrics.face_y = 0
            rule.left = max(0, left)
            rule.right = max(0, right)
            rule.top = max(0, top)
            rule.bottom = max(0, bottom)
        }
        let span = size == .stretch && metrics.face_width > 0.9 * metrics.face_height ? 1 : min(columns, maximumColumns)
        let width = ink.size.width / relativeWidth
        let height = ink.size.height / relativeHeight
        let originX = ink.origin.x - width * relativeX
        let originY = ink.origin.y - height * relativeY
        let (sx, sy) = rule.scale(width: width, height: height, metrics: metrics, columns: span)
        let scaledWidth = width * sx, scaledHeight = height * sy
        let groupX = originX + width / 2 - scaledWidth / 2
        let groupY = originY + height / 2 - scaledHeight / 2
        let x = rule.alignedX(groupX, width: scaledWidth, metrics: metrics, columns: span)
        let y = rule.alignedY(groupY, height: scaledHeight, metrics: metrics)
        return CGRect(x: x + scaledWidth * relativeX, y: y + scaledHeight * relativeY,
                      width: sx * ink.size.width, height: sy * ink.size.height)
    }

    private func scale(width: Double, height groupHeight: Double, metrics: FontCellMetrics, columns: Int) -> (Double, Double) {
        guard size != .none else { return (1, 1) }
        let targetHeight = height == .cell ? metrics.face_height : (columns > 1 ? metrics.icon_height : metrics.icon_height_single)
        var sx = (Double(columns) - (left + right)) * metrics.face_width / width
        var sy = (1 - (bottom + top)) * targetHeight / groupHeight
        switch size {
        case .fit:
            sy = min(1, sx, sy)
            sx = sy
        case .cover:
            sy = min(sx, sy)
            sx = sy
        case .fitCoverOne:
            // A second free cell gives a wide icon room, but must never cause
            // a small icon to grow more than its single-cell scale.
            sy = min(sx, sy)
            if columns > 1 && sy > 1 {
                sy = max(1, scale(width: width, height: groupHeight, metrics: metrics, columns: 1).1)
            }
            sx = sy
        case .stretch, .none: break
        }
        if let ratio = maximumAspect, width * sx > groupHeight * sy * ratio {
            sx = groupHeight * sy * ratio / width
        }
        return (sx, sy)
    }

    private func alignedY(_ origin: Double, height: Double, metrics: FontCellMetrics) -> Double {
        if size == .none && vertical == .none { return origin }
        let start = metrics.face_y + bottom * metrics.face_height
        let end = metrics.face_y + (metrics.face_height - height - top * metrics.face_height)
        switch vertical {
        case .none: return end < start ? (start + end) / 2 : max(start, min(origin, end))
        case .start: return start
        case .end: return end
        case .center, .centerOne: return (start + end) / 2
        }
    }

    private func alignedX(_ origin: Double, width: Double, metrics: FontCellMetrics, columns: Int) -> Double {
        if size == .none && horizontal == .none { return origin }
        let start = left * metrics.face_width
        let rightPadding = right * metrics.face_width
        let span = metrics.face_width + Double(columns - 1) * Double(metrics.cell_width)
        let end = span - width - rightPadding
        switch horizontal {
        case .none: return max(start, min(origin, end))
        case .start: return start
        case .end: return max(start, end)
        case .center: return max(start, (start + end) / 2)
        case .centerOne: return max(start, (start + (metrics.face_width - width - rightPadding)) / 2)
        }
    }
}
