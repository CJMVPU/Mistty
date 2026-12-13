// Powerline separator geometry uses the full rendered width, including glyphs
// spanning multiple cells. Mirror the finished coverage for matching left edges.
nonisolated struct TerminalPowerlineDrawing {
    let width: Int, height: Int, thickness: Int
    let pixels: UnsafeMutablePointer<UInt8>
    let sink: UnsafeMutableRawPointer
    let rasterize: RasterizeSpritePath

    func draw(_ codepoint: UInt32) -> Bool {
        let w = Double(width), h = Double(height)
        let drawn = withUnsafeTemporaryAllocation(of: SpritePathElement.self, capacity: 6) { path in
            func paint(_ count: Int, _ mode: SpritePaint) -> Bool {
                rasterize(sink, path.baseAddress!, count, Double(thickness), mode.rawValue)
            }
            switch codepoint {
            case 0xe0b0...0xe0b3:
                let x = codepoint == 0xe0b2 ? w : 0
                path[0] = .move(x, 0)
                path[1] = .line(w - x, h / 2)
                path[2] = .line(x, h)
                if codepoint.isMultiple(of: 2) {
                    path[3] = .close
                    return paint(4, .fill)
                }
                return paint(3, .deviceStroke)
            case 0xe0b4...0xe0b7:
                let inside = !codepoint.isMultiple(of: 2)
                let r = min(w, h / 2), control = r * ((2.0.squareRoot() - 1) * 4 / 3)
                path[0] = .move(0, 0)
                var index = 1
                if inside {
                    // Horizontal end segments keep both ends of the inset stroke perpendicular.
                    path[index] = .line(1, 0)
                    index += 1
                }
                path[index] = .cubic(control, 0, r, r - control, r, r)
                path[index + 1] = .line(r, h - r)
                path[index + 2] = .cubic(r, h - r + control, control, h, inside ? 1 : 0, h)
                path[index + 3] = inside ? .line(0, h) : .close
                return paint(index + 4, inside ? .innerStroke : .fill)
            case 0xe0b8, 0xe0ba, 0xe0bc, 0xe0be:
                path[0] = .move(codepoint == 0xe0ba ? w : 0, 0)
                path[1] = .line(w, codepoint >= 0xe0bc ? 0 : h)
                path[2] = .line(codepoint == 0xe0be ? w : 0, h)
                path[3] = .close
                return paint(4, .fill)
            case 0xe0d2, 0xe0d4:
                for bottom in [false, true] {
                    let edge = bottom ? h : 0
                    let inner = h / 2 + (bottom ? 1 : -1) * Double(thickness) / 2
                    path[0] = .move(0, edge)
                    path[1] = .line(w, edge)
                    path[2] = .line(w / 2, inner)
                    path[3] = .line(0, inner)
                    path[4] = .close
                    guard paint(5, .fill) else { return false }
                }
                return true
            default: preconditionFailure("Unsupported Powerline separator")
            }
        }
        guard drawn else { return false }
        switch codepoint {
        case 0xe0b3, 0xe0b6, 0xe0b7, 0xe0d4:
            // Both sides have the same transparent padding. Reverse in place
            // before the atlas trims it, preserving antialiasing byte for byte.
            let stride = width + 2 * (width / 4)
            for y in 0..<(height + 2 * (height / 4)) {
                var row = UnsafeMutableBufferPointer(start: pixels + y * stride, count: stride)
                row.reverse()
            }
        default: break
        }
        return true
    }
}
