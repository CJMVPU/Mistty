import Darwin

/// Diagonal box strokes extend half a pixel past each cell corner to join
/// across cells. The upper/lower endpoints stay one cell apart for wide glyphs.
nonisolated enum TerminalDiagonalSprite {
    case rising, falling, cross, invertedCross

    init?(codepoint: UInt32) {
        switch codepoint {
        case 0x2571, 0xe0bb, 0xe0bd: self = .rising
        case 0x2572, 0xe0b9, 0xe0bf: self = .falling
        case 0x2573: self = .cross
        case 0x1fbbd: self = .invertedCross
        default: return nil
        }
    }

    /// A butt-capped line is a quadrilateral. Sample its four horizontal spans
    /// per pixel row, rounding crossings to the nearest quarter-pixel.
    private struct Stroke {
        typealias Point = SIMD2<Double>
        var vertices: InlineArray<4, Point>

        init(cellWidth: Int, height: Int, padding: Point, thickness: Int, rising: Bool) {
            let w = Double(cellWidth), h = Double(height)
            let sx = 0.5 * min(1, w / h), sy = 0.5 * min(1, h / w)
            let start = padding + Point(rising ? w + sx : -sx, -sy)
            let end = padding + Point(rising ? -sx : w + sx, h + sy)
            let d = end - start
            let normal = Point(-d.y, d.x) / hypot(d.x, d.y) * (max(Double(thickness), 1.0 / 256) / 2)
            vertices = [(start + normal) * 4, (start - normal) * 4, (end - normal) * 4, (end + normal) * 4]
        }

        func spans(row: Int) -> InlineArray<4, Range<Int>> {
            var spans = InlineArray<4, Range<Int>>(repeating: 0..<0)
            for sample in 0..<4 {
                let y = Double(row * 4 + sample) + 0.5
                var left = Int.max, right = Int.min
                for edge in 0..<4 {
                    var a = vertices[edge], b = vertices[(edge + 1) % 4]
                    if b.y < a.y { swap(&a, &b) }
                    guard a.y < y, y <= b.y else { continue }
                    let slope = (b.x - a.x) / (b.y - a.y)
                    let x = Int((a.x + slope * (y - a.y)).rounded())
                    left = min(left, x)
                    right = max(right, x)
                }
                if left < right { spans[sample] = left..<right }
            }
            return spans
        }
    }

    private static func alpha(_ spans: borrowing InlineArray<4, Range<Int>>, at x: Int) -> Int {
        var count = 0
        let left = x * 4
        for i in 0..<4 {
            let span = spans[i]
            count += max(0, min(left + 4, span.upperBound) - max(left, span.lowerBound))
        }
        return max(0, count * 16 - 1)
    }

    func insert(into atlas: TerminalGlyphAtlas, cellWidth: Int, canvasWidth: Int, height: Int,
                thickness: Int, glyph: inout AtlasGlyph) -> TerminalGlyphAtlas.Status {
        precondition(atlas.depth == 1)
        let px = canvasWidth / 4, py = height / 4
        let width = canvasWidth + 2 * px, rows = height + 2 * py
        let (size, overflow) = width.multipliedReportingOverflow(by: rows)
        guard !overflow, let memory = calloc(max(1, size), 1) else { return .outOfMemory }
        defer { free(memory) }
        let pixels = memory.assumingMemoryBound(to: UInt8.self)
        let inverted = self == .invertedCross
        let xRange = inverted ? px..<(px + canvasWidth) : 0..<width
        let yRange = inverted ? py..<(py + height) : 0..<rows
        var left = xRange.upperBound, right = xRange.lowerBound
        var top = yRange.upperBound, bottom = yRange.lowerBound
        if cellWidth > 0 && height > 0 {
            let padding = Stroke.Point(Double(px), Double(py))
            for isRising in [true, false] {
                if self == .rising && !isRising || self == .falling && isRising { continue }
                let stroke = Stroke(cellWidth: cellWidth, height: height, padding: padding,
                                    thickness: thickness, rising: isRising)
                for y in yRange {
                    let spans = stroke.spans(row: y)
                    var minimum = xRange.upperBound, maximum = xRange.lowerBound
                    for sample in 0..<4 where !spans[sample].isEmpty {
                        minimum = min(minimum, spans[sample].lowerBound / 4)
                        maximum = max(maximum, (spans[sample].upperBound + 3) / 4)
                    }
                    let x0 = max(minimum, xRange.lowerBound), x1 = min(maximum, xRange.upperBound)
                    guard x0 < x1 else { continue }
                    let row = pixels + y * width
                    for x in x0..<x1 {
                        let alpha = Self.alpha(spans, at: x)
                        let old = Int(row[x])
                        row[x] = UInt8(alpha + old - alpha * old / 255)
                    }
                }
            }
            // Preserve the cropped bearings even when a thick stroke fills
            // the inverted symbol completely.
            for y in yRange {
                let row = pixels + y * width
                if inverted {
                    for x in xRange { row[x] = 255 - row[x] }
                }
                var start = xRange.lowerBound, end = xRange.upperBound
                while start < end, row[start] == 0 { start += 1 }
                guard start < end else { continue }
                while row[end - 1] == 0 { end -= 1 }
                left = min(left, start)
                right = max(right, end)
                top = min(top, y)
                bottom = y + 1
            }
        }
        glyph = .init(region: .init(x: 0, y: 0, width: UInt32(max(0, right - left)), height: UInt32(max(0, bottom - top))),
                      offset_x: Int32(left - px), offset_y: Int32(height + py - top))
        let source = glyph.region.width > 0 ? UnsafeRawPointer(pixels + top * width + left) : nil
        let status = atlas.insert(&glyph.region, source: source, stride: width)
        return status
    }
}
