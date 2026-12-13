import CoreGraphics

/// Geometric shapes and Unicode Symbols for Legacy Computing. Mosaic vertices
/// use the cell dimensions even when the backing glyph spans several cells.
nonisolated struct TerminalLegacySymbols {
    let context: CGContext
    let width: Int
    let height: Int
    let thickness: Int
    let canvasWidth: Int

    // Walk the ten possible perimeter vertices counterclockwise from top left.
    // A set bit includes that vertex in the polygon for U+1FB3C ... U+1FB67.
    private static let mosaics: [UInt16] = [
        0x01c, 0x02c, 0x01a, 0x02a, 0x019, 0x32a, 0x12a, 0x32c, 0x12c, 0x328, 0x0ac,
        0x070, 0x068, 0x0b0, 0x0a8, 0x130, 0x2a9, 0x0a9, 0x269, 0x069, 0x229, 0x06a,
        0x135, 0x125, 0x133, 0x123, 0x131, 0x203, 0x103, 0x205, 0x105, 0x209, 0x185,
        0x159, 0x149, 0x199, 0x189, 0x119, 0x380, 0x181, 0x340, 0x141, 0x320, 0x143
    ]

    private func block(_ x: Int, _ y: Int, _ w: Int, _ h: Int, gray: CGFloat = 1) {
        context.setFillColor(gray: gray, alpha: 1)
        context.fill(CGRect(x: x, y: y, width: w, height: h))
    }

    private func stripe(_ index: Int, vertical: Bool) {
        let size = vertical ? width : height
        let start = size - (size * (8 - index) + 4) / 8
        let length = (size * (index + 1) + 4) / 8 - start
        if vertical { block(start, 0, length, height) } else { block(0, start, width, length) }
    }

    private func blocks(_ cp: Int) {
        let dx = (width + 4) / 8, dy = (height + 4) / 8
        let halfW = (width + 1) / 2, halfH = (height + 1) / 2
        let medium: CGFloat = 128 / 255
        switch cp {
        case 0x1fb70...0x1fb75: stripe(cp - 0x1fb70 + 1, vertical: true)
        case 0x1fb76...0x1fb7b: stripe(cp - 0x1fb76 + 1, vertical: false)
        case 0x1fb7c...0x1fb7f:
            block(cp < 0x1fb7e ? 0 : width - dx, 0, dx, height)
            block(0, cp == 0x1fb7c || cp == 0x1fb7f ? height - dy : 0, width, dy)
        case 0x1fb80:
            block(0, 0, width, dy)
            block(0, height - dy, width, dy)
        case 0x1fb81:
            for n in [0, 2, 4, 7] { stripe(n, vertical: false) }
        case 0x1fb82...0x1fb86:
            block(0, 0, width, (height * [2, 3, 5, 6, 7][cp - 0x1fb82] + 4) / 8)
        case 0x1fb87...0x1fb8b:
            let size = (width * [2, 3, 5, 6, 7][cp - 0x1fb87] + 4) / 8
            block(width - size, 0, size, height)
        case 0x1fb8c, 0x1fb8d: block(cp == 0x1fb8c ? 0 : width - halfW, 0, halfW, height, gray: medium)
        case 0x1fb8e, 0x1fb8f: block(0, cp == 0x1fb8e ? 0 : height - halfH, width, halfH, gray: medium)
        case 0x1fb90...0x1fb94:
            guard cp != 0x1fb93 else { return } // Unassigned.
            block(0, 0, width, height, gray: medium)
            if cp == 0x1fb91 { block(0, 0, width, halfH) }
            if cp == 0x1fb92 { block(0, height - halfH, width, halfH) }
            if cp == 0x1fb94 { block(width - halfW, 0, halfW, height) }
        case 0x1fb95, 0x1fb96:
            let rows = max(1, (height * 4 + width / 2) / width)
            for y in 0..<rows {
                for x in 0..<4 where (x + y) % 2 == cp - 0x1fb95 {
                    let x0 = width * x / 4, y0 = height * y / rows
                    block(x0, y0, width * (x + 1) / 4 - x0, height * (y + 1) / rows - y0)
                }
            }
        case 0x1fb97:
            block(0, height / 4, canvasWidth, height / 2 - height / 4)
            block(0, 3 * height / 4, canvasWidth, height - 3 * height / 4)
        case 0x1fbce, 0x1fbcf: block(0, 0, (width * (cp == 0x1fbce ? 2 : 1) + 1) / 3, height)
        case 0x1fbe4, 0x1fbe5: block((width - halfW) / 2, cp == 0x1fbe4 ? 0 : height - halfH, halfW, halfH)
        case 0x1fbe6, 0x1fbe7: block(cp == 0x1fbe6 ? 0 : width - halfW, (height - halfH) / 2, halfW, halfH)
        default: break
        }
    }

    private func circlePiece(_ cp: Int) {
        let w = CGFloat(canvasWidth), h = CGFloat(height)
        let size: CGFloat
        let x, y: CGFloat
        if cp >= 0x1ce0b {
            size = 2
            x = cp == 0x1ce0b ? 0 : 1
            y = 0
        } else {
            let i = cp - 0x1cc30
            let inner = (1...2).contains(i % 4) && (1...2).contains(i / 4)
            size = inner ? 2 : 4
            x = CGFloat(i % 4) - (inner ? 1 : 0)
            y = CGFloat(i / 4) - (inner ? 1 : 0)
        }
        let inset = CGFloat(thickness) / 2
        let bounds = CGRect(x: -x * w, y: -y * h, width: size * w, height: cp >= 0x1ce0b ? h : size * h)
        context.strokeEllipse(in: bounds.insetBy(dx: inset, dy: inset))
    }

    func draw(_ scalar: UInt32) -> Bool {
        let cp = Int(scalar)
        let w = CGFloat(width), h = CGFloat(height)
        let x = (w / 2).rounded(), y = (h / 2).rounded()
        let corners = [CGPoint.zero, CGPoint(x: w, y: 0), CGPoint(x: w, y: h), CGPoint(x: 0, y: h)]
        let edges = [CGPoint(x: x, y: 0), CGPoint(x: w, y: y), CGPoint(x: x, y: h), CGPoint(x: 0, y: y)]
        let bounds = CGRect(x: 0, y: 0, width: canvasWidth, height: height)
        func polygon(_ points: [CGPoint], outline: Bool = false) {
            let path = CGMutablePath()
            path.addLines(between: points)
            path.closeSubpath()
            context.addPath(path)
            if outline {
                context.clip()
                context.addPath(path)
                context.setLineWidth(CGFloat(thickness * 2))
                context.strokePath()
            } else { context.fillPath() }
        }
        func line(_ a: CGPoint, _ b: CGPoint) { context.strokeLineSegments(between: [a, b]) }
        func invert() {
            context.setBlendMode(.difference)
            context.fill(bounds)
        }
        func triangle(_ i: Int) {
            polygon([CGPoint(x: x, y: y), corners[(i + 3) % 4], corners[i]])
        }
        func circle(_ point: CGPoint, filled: Bool) {
            let radius = min(w, h) / 2
            let frame = CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius)
            if filled { context.fillEllipse(in: frame) } else {
                let inset = CGFloat(thickness) / 2
                context.strokeEllipse(in: frame.insetBy(dx: inset, dy: inset))
            }
        }
        context.setLineWidth(CGFloat(thickness))
        switch cp {
        case 0x25e2...0x25e5, 0x25f8...0x25fa, 0x25ff, 0x1fb9c...0x1fb9f:
            let i: Int
            if cp >= 0x1fb9c {
                i = cp - 0x1fb9c
                context.setFillColor(gray: 128 / 255, alpha: 1)
            } else if cp <= 0x25e5 {
                i = (cp - 0x25e2 + 2) % 4
            } else {
                i = cp == 0x25ff ? 2 : [0, 1, 3][cp - 0x25f8]
            }
            polygon([corners[i], corners[(i + 1) % 4], corners[(i + 3) % 4]], outline: (0x25f8...0x25ff).contains(cp))
        case 0x1fb3c...0x1fb67:
            let mask = Self.mosaics[cp - 0x1fb3c]
            let points: [CGPoint] = [.zero, .init(x: 0, y: h / 3), .init(x: 0, y: 2 * h / 3), corners[3],
                                     .init(x: w / 2, y: h), corners[2], .init(x: w, y: 2 * h / 3),
                                     .init(x: w, y: h / 3), corners[1], .init(x: w / 2, y: 0)]
            polygon(points.indices.compactMap { mask & (1 << $0) == 0 ? nil : points[$0] })
        case 0x1fb68...0x1fb6f:
            triangle(cp % 4)
            if cp < 0x1fb6c { invert() }
        case 0x1fb70...0x1fb97, 0x1fbce, 0x1fbcf, 0x1fbe4...0x1fbe7: blocks(cp)
        case 0x1fb98, 0x1fb99:
            context.clip(to: bounds)
            let count = max(1, width / max(1, 2 * thickness))
            let step = (w / CGFloat(count)).rounded()
            for n in -count...count {
                let offset = CGFloat(n) * step
                line(.init(x: offset + (cp == 0x1fb98 ? 0 : w), y: 0), .init(x: offset + (cp == 0x1fb98 ? w : 0), y: h))
            }
        case 0x1fb9a, 0x1fb9b:
            triangle(cp % 2 == 0 ? 1 : 0)
            triangle(cp % 2 == 0 ? 3 : 2)
        case 0x1fba0...0x1fbae, 0x1fbbe, 0x1fbbf:
            let bits = [1, 2, 4, 8, 5, 10, 12, 3, 9, 6, 14, 13, 11, 7, 15]
            let mask = cp == 0x1fbbe ? 8 : cp == 0x1fbbf ? 15 : bits[cp - 0x1fba0]
            if cp >= 0x1fbbe { context.clip(to: bounds) }
            for i in 0..<4 where mask & (1 << i) != 0 { line(edges[i < 2 ? 0 : 2], edges[i.isMultiple(of: 2) ? 3 : 1]) }
            if cp >= 0x1fbbe { invert() }
        case 0x1fbd0...0x1fbdf:
            let paths = [[5, 6], [2, 3], [0, 5], [3, 8], [0, 7], [1, 8], [2, 7], [1, 6],
                         [0, 4, 2], [2, 4, 8], [6, 4, 8], [0, 4, 6], [0, 7, 2], [2, 3, 8], [6, 1, 8], [0, 5, 6]]
            let points = paths[cp - 0x1fbd0].map { CGPoint(x: CGFloat($0 % 3) * w / 2, y: CGFloat($0 / 3) * h / 2) }
            for (a, b) in zip(points, points.dropFirst()) { line(a, b) }
        case 0x1cc30...0x1cc3f, 0x1ce0b, 0x1ce0c:
            context.clip(to: bounds)
            circlePiece(cp)
        case 0x1fbe0...0x1fbe3, 0x1fbe8...0x1fbef, 0x1ce00, 0x1ce01:
            context.clip(to: bounds)
            let centers = [CGPoint(x: w / 2, y: 0), CGPoint(x: w, y: h / 2), CGPoint(x: w / 2, y: h), CGPoint(x: 0, y: h / 2)]
            if cp == 0x1ce00 || cp == 0x1ce01 {
                circle(centers[cp == 0x1ce00 ? 3 : 0], filled: false)
                circle(centers[cp == 0x1ce00 ? 1 : 2], filled: false)
            } else if cp >= 0x1fbec {
                circle(corners[[1, 3, 2, 0][cp - 0x1fbec]], filled: true)
            } else { circle(centers[cp % 4], filled: cp >= 0x1fbe8) }
        default: return false
        }
        context.flush()
        return true
    }
}
