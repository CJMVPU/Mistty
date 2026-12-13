import CoreGraphics
import GhosttyKit

/// Draw into the padded mask owned by the font grid. Pixel-aligned segments
/// and antialiased paths share this plane, in drawing order, before packing.
nonisolated func rasterizeVectorMask(_ metrics: UnsafePointer<FontCellMetrics>, _ scalar: UInt32, _ width: UInt32,
                                     _ pixels: UnsafeMutablePointer<UInt8>, _ count: Int, _ result: UnsafeMutablePointer<AtlasGlyph>) -> Bool {
    let w = Int(width), h = Int(metrics.pointee.cell_height)
    let px = w / 4, py = h / 4, stride = w + px * 2, rows = h + py * 2
    guard w > 0, h > 0, metrics.pointee.cell_width > 0, count == stride * rows else { return false }
    let usesPath: Bool
    switch scalar {
    case 0x256d...0x2570, 0xe0b0...0xe0b8, 0xe0ba, 0xe0bc, 0xe0be, 0xe0d2, 0xe0d4, 0xf5d0...0xf60d,
         TerminalDecoration.dotted.rawValue, TerminalDecoration.curly.rawValue:
        usesPath = true
    default: usesPath = false
    }
    pixels.initialize(repeating: 0, count: count)
    guard let context = CGContext(data: pixels, width: stride, height: rows, bitsPerComponent: 8, bytesPerRow: stride,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
    context.translateBy(x: CGFloat(px), y: CGFloat(rows - py))
    context.scaleBy(x: 1, y: -1)
    context.setStrokeColor(gray: 1, alpha: 1)
    context.setFillColor(gray: 1, alpha: 1)
    let drawn = withExtendedLifetime(context) {
        if !usesPath {
            return TerminalLegacySymbols(context: context, width: Int(metrics.pointee.cell_width), height: h,
                                         thickness: Int(metrics.pointee.box_thickness), canvasWidth: w).draw(scalar)
        }
        return drawTerminalVectorGlyph(scalar, metrics, width, pixels, Unmanaged.passUnretained(context).toOpaque()) { raw, nodes, n, width, mode in
            let canvas = Unmanaged<CGContext>.fromOpaque(raw).takeUnretainedValue()
            return canvas.paintSprite(.init(start: nodes, count: n), width: width, mode: mode)
        }
    }
    guard drawn else { return false }

    var left = stride, right = 0, top = rows, bottom = 0
    for y in 0..<rows {
        let row = UnsafeBufferPointer(start: pixels + y * stride, count: stride)
        guard let first = row.firstIndex(where: { $0 != 0 }), let last = row.lastIndex(where: { $0 != 0 }) else { continue }
        left = min(left, first)
        right = max(right, last + 1)
        top = min(top, y)
        bottom = y + 1
    }
    if bottom == 0 {
        right = stride
        bottom = rows
    }
    result.pointee = .init(region: .init(x: UInt32(left), y: UInt32(top), width: UInt32(right - left), height: UInt32(bottom - top)),
                           offset_x: Int32(left - px), offset_y: Int32(rows - top - py))
    return true
}

private nonisolated extension CGContext {
    func paintSprite(_ nodes: UnsafeBufferPointer<SpritePathElement>, width: Double, mode: UInt8) -> Bool {
        guard let paint = SpritePaint(rawValue: mode) else { return false }
        let path = CGMutablePath()
        for node in nodes {
            let point = CGPoint(x: node.x, y: node.y)
            switch node.verb {
            case GHOSTTY_SPRITE_MOVE: path.move(to: point)
            case GHOSTTY_SPRITE_LINE: path.addLine(to: point)
            case GHOSTTY_SPRITE_CUBIC:
                path.addCurve(to: CGPoint(x: node.c, y: node.d), control1: point, control2: CGPoint(x: node.a, y: node.b))
            case GHOSTTY_SPRITE_ARC:
                path.addArc(center: point, radius: node.a, startAngle: node.b, endAngle: node.c, clockwise: false)
            case GHOSTTY_SPRITE_CLOSE: path.closeSubpath()
            default: return false
            }
        }
        saveGState()
        defer { restoreGState() }
        addPath(path)
        switch paint {
        case .fill: fillPath()
        case .innerStroke:
            // Clip to the closed outline but only stroke the open arc. The
            // horizontal ends must meet the neighbouring cell without a seam.
            clip()
            addPath(path)
            setLineWidth(width * 2)
            strokePath()
        case .stroke, .deviceStroke, .roundStroke:
            setLineCap(paint == .roundStroke ? .round : .butt)
            setLineWidth(width)
            strokePath()
        }
        flush()
        return true
    }
}
