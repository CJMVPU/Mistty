import Darwin

/// Box corners and the private-use branch drawing characters U+F5D0...U+F60D.
/// Branch layouts follow the character set introduced by Kitty.
nonisolated struct TerminalBranchDrawing {
    let width: Int, height: Int, thickness: Int
    let canvasWidth: Int
    let pixels: UnsafeMutablePointer<UInt8>
    let sink: UnsafeMutableRawPointer
    let rasterize: RasterizeSpritePath

    private var left: Int { max(0, width - thickness) / 2 }
    private var top: Int { max(0, height - thickness) / 2 }
    private var centerX: Double { Double(left) + Double(thickness) / 2 }
    private var centerY: Double { Double(top) + Double(thickness) / 2 }

    private func box(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, alpha: UInt8 = 255) {
        let px = canvasWidth / 4, py = height / 4, stride = canvasWidth + 2 * px
        let x = max(0, px + min(x0, x1)), endX = min(stride, px + max(x0, x1))
        let y = max(0, py + min(y0, y1)), endY = min(height + 2 * py, py + max(y0, y1))
        guard x < endX, y < endY else { return }
        for row in y..<endY { memset(pixels + row * stride + x, Int32(alpha), endX - x) }
    }

    private enum Segment { case horizontal, vertical, topLeft, topRight, bottomLeft, bottomRight }

    // Stroke order matters at antialiased junctions.
    private static let junctions: [[Segment]] = [
        [.bottomRight], [.bottomLeft], [.topRight], [.topLeft],
        [.vertical, .topRight], [.vertical, .bottomRight], [.topRight, .bottomRight],
        [.vertical, .topLeft], [.vertical, .bottomLeft], [.topLeft, .bottomLeft],
        [.bottomLeft, .horizontal], [.bottomRight, .horizontal], [.bottomRight, .bottomLeft],
        [.topLeft, .horizontal], [.topRight, .horizontal], [.topRight, .topLeft],
        [.vertical, .topLeft, .topRight], [.vertical, .bottomLeft, .bottomRight],
        [.horizontal, .bottomLeft, .topLeft], [.horizontal, .topRight, .bottomRight],
        [.vertical, .topLeft, .bottomRight], [.vertical, .topRight, .bottomLeft],
        [.horizontal, .topLeft, .bottomRight], [.horizontal, .topRight, .bottomLeft],
    ]

    private func segment(_ segment: Segment) -> Bool {
        switch segment {
        case .horizontal:
            box(0, top, width, top + thickness)
            return true
        case .vertical:
            box(left, 0, left + thickness, height)
            return true
        default: break
        }
        let right = segment == .bottomRight || segment == .topRight
        let bottom = segment == .bottomLeft || segment == .bottomRight
        let r = Double(min(width, height)) / 2
        let rx = right ? r : -r, ry = bottom ? r : -r
        let cx = centerX, cy = centerY
        return withUnsafeTemporaryAllocation(of: SpritePathElement.self, capacity: 4) { path in
            path[0] = .move(cx, bottom ? Double(height) : 0)
            path[1] = .line(cx, cy + ry)
            path[2] = .cubic(cx, cy + ry / 4, cx + rx / 4, cy, cx + rx, cy)
            path[3] = .line(right ? Double(width) : 0, cy)
            return rasterize(sink, path.baseAddress!, 4, Double(thickness), SpritePaint.stroke.rawValue)
        }
    }

    private func faded(horizontal: Bool, reversed: Bool) {
        let length = horizontal ? width : height
        guard length > 0 else { return }
        var color: Double = reversed ? 0 : 255
        let step = (reversed ? 255.0 : -255.0) / Double(length)
        for i in 0..<length {
            let alpha = UInt8(color.rounded())
            if horizontal {
                box(i, top, i + 1, top + thickness, alpha: alpha)
            } else {
                box(left, i, left + thickness, i + 1, alpha: alpha)
            }
            color += step
        }
    }

    private struct Legs: OptionSet {
        let rawValue: UInt8
        static let up = Self(rawValue: 1), right = Self(rawValue: 2), down = Self(rawValue: 4), left = Self(rawValue: 8)
    }

    private static let legs: [Legs] = [
        [], .right, .left, [.left, .right], .down, .up, [.up, .down], [.right, .down],
        [.left, .down], [.up, .right], [.up, .left], [.up, .down, .right], [.up, .down, .left],
        [.down, .left, .right], [.up, .left, .right], [.up, .down, .left, .right],
    ]

    private func node(_ legs: Legs, filled: Bool) {
        let cx = centerX, cy = centerY, halfStroke = Double(thickness) / 2
        let radius = min(cx, cy, Double(width) - cx, Double(height) - cy)
        if legs.contains(.up) { box(left, 0, left + thickness, Int(ceil(cy - radius + halfStroke))) }
        if legs.contains(.right) { box(Int(floor(cx + radius - halfStroke)), top, width, top + thickness) }
        if legs.contains(.down) { box(left, Int(floor(cy + radius - halfStroke)), left + thickness, height) }
        if legs.contains(.left) { box(0, top, Int(ceil(cx - radius + halfStroke)), top + thickness) }
        withUnsafeTemporaryAllocation(of: SpritePathElement.self, capacity: 2) { path in
            path[0] = .arc(cx, cy, radius: filled ? radius : radius - halfStroke, from: 0, to: 2 * .pi)
            path[1] = .close
            // Branch connectors survive a failed or degenerate node, as on the original canvas.
            _ = rasterize(sink, path.baseAddress!, 2, Double(thickness), (filled ? SpritePaint.fill : .stroke).rawValue)
        }
    }

    func draw(_ codepoint: UInt32) -> Bool {
        switch codepoint {
        case 0x256d: return segment(.bottomRight)
        case 0x256e: return segment(.bottomLeft)
        case 0x256f: return segment(.topLeft)
        case 0x2570: return segment(.topRight)
        case 0xf5d0: return segment(.horizontal)
        case 0xf5d1: return segment(.vertical)
        case 0xf5d2...0xf5d5: faded(horizontal: codepoint <= 0xf5d3, reversed: codepoint % 2 == 1)
        case 0xf5d6...0xf5ed:
            for part in Self.junctions[Int(codepoint - 0xf5d6)] {
                guard segment(part) else { return false }
            }
        case 0xf5ee...0xf60d: node(Self.legs[Int(codepoint - 0xf5ee) / 2], filled: codepoint % 2 == 0)
        default: preconditionFailure("Unsupported branch glyph")
        }
        return true
    }
}
