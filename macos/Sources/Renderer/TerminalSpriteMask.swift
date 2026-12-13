import Darwin

// Grid mosaics, block elements and Braille use at most eight pixel-aligned boxes.
// Keep their ink bounds while building the mask so it can be drawn directly
// into the packed atlas, including transparent gaps between disconnected dots.
nonisolated struct TerminalSpriteMask {
    private struct Box {
        var x = 0, y = 0, width = 0, height = 0
    }

    private var boxes = InlineArray<8, Box>(repeating: Box())
    private var count = 0
    private var left = Int.max, top = Int.max, right = 0, bottom = 0
    private var alpha: Int32 = 255
    let canvasWidth: Int
    let height: Int
    var verticalOffset = 0

    init?(codepoint: UInt32, cellWidth: Int, canvasWidth: Int, height: Int, thickness: Int) {
        self.canvasWidth = canvasWidth
        self.height = height
        switch codepoint {
        case 0x2500...0x256c, 0x2574...0x257f, 0x1cc1b...0x1cc1e, 0x1ce16...0x1ce19, 0x1fbaf:
            drawBoxCharacter(codepoint, width: cellWidth, thickness: thickness)
        case 0x2580...0x259f: block(codepoint, width: cellWidth)
        case 0x2800...0x28ff: braille(UInt8(truncatingIfNeeded: codepoint))
        case 0x1cc21...0x1cc2f: separatedMosaic(pattern: Int(codepoint - 0x1cc20), rows: 2)
        case 0x1cd00...0x1cde5: mosaic(pattern: Int(Self.octants[Int(codepoint - 0x1cd00)]), width: cellWidth, rows: 4)
        case 0x1ce51...0x1ce8f: separatedMosaic(pattern: Int(codepoint - 0x1ce50), rows: 3)
        case 0x1ce90...0x1ceaf: sixteenth(Int(codepoint - 0x1ce90), width: cellWidth)
        case 0x1fb00...0x1fb3b:
            let index = Int(codepoint - 0x1fb00)
            mosaic(pattern: index + index / 20 + 1, width: cellWidth, rows: 3)
        default: return nil
        }
    }

    private mutating func box(_ x: Int, _ y: Int, _ width: Int, _ height: Int) {
        guard width > 0, height > 0 else { return }
        boxes[count] = Box(x: x, y: y, width: width, height: height)
        count += 1
        left = min(left, x)
        top = min(top, y)
        right = max(right, x + width)
        bottom = max(bottom, y + height)
    }

    mutating func clippedBox(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) {
        let x = max(-canvasWidth / 4, min(x0, x1))
        let y = max(-height / 4, min(y0, y1))
        let endX = min(canvasWidth + canvasWidth / 4, max(x0, x1))
        let endY = min(height + height / 4, max(y0, y1))
        box(x, y, endX - x, endY - y)
    }

    // Fractions round to the nearest pixel, with ties away from zero.
    // On odd dimensions opposing quadrants intentionally overlap by a pixel.
    private mutating func block(_ cp: UInt32, width: Int) {
        switch cp {
        case 0x2580: box(0, 0, width, (height + 1) / 2)
        case 0x2581...0x2588:
            let rows = (height * Int(cp - 0x2580) + 4) / 8
            box(0, height - rows, width, rows)
        case 0x2589...0x258f: box(0, 0, (width * Int(0x2590 - cp) + 4) / 8, height)
        case 0x2590: box(width / 2, 0, (width + 1) / 2, height)
        case 0x2591...0x2593:
            alpha = Int32(cp - 0x2590) * 64
            box(0, 0, width, height)
        case 0x2594: box(0, 0, width, (height + 4) / 8)
        case 0x2595:
            let columns = (width + 4) / 8
            box(width - columns, 0, columns, height)
        default:
            let quadrants: InlineArray<10, UInt8> = [4, 8, 1, 13, 9, 7, 11, 2, 6, 14]
            let pattern = quadrants[Int(cp - 0x2596)]
            for index in 0..<4 where pattern & (1 << index) != 0 {
                box(index & 1 == 0 ? 0 : width / 2, index & 2 == 0 ? 0 : height / 2,
                    (width + 1) / 2, (height + 1) / 2)
            }
        }
    }

    private mutating func braille(_ pattern: UInt8) {
        var spacingX = canvasWidth / 4, spacingY = height / 8
        var marginX = spacingX / 2, marginY = spacingY / 2
        var dot = min(spacingX, spacingY)
        var spareX = canvasWidth - 2 * marginX - spacingX - 2 * dot
        var spareY = height - 2 * marginY - 3 * spacingY - 4 * dot
        // Reserve a visible dot first. Distribute the remaining pixels to
        // a minimum margin, then spacing, margins and finally a larger dot.
        if dot == 0 && spareX >= 2 && spareY >= 4 {
            dot = 1
            spareX -= 2
            spareY -= 4
        }
        if marginX == 0 && spareX >= 2 {
            marginX = 1
            spareX -= 2
        }
        if marginY == 0 && spareY >= 2 {
            marginY = 1
            spareY -= 2
        }
        if spareX >= 1 {
            spacingX += 1
            spareX -= 1
        }
        if spareY >= 3 {
            spacingY += 1
            spareY -= 3
        }
        if spareX >= 2 {
            marginX += 1
            spareX -= 2
        }
        if spareY >= 2 {
            marginY += 1
            spareY -= 2
        }
        if spareX >= 2 && spareY >= 4 { dot += 1 }

        // Unicode numbers the upper three dots down each column, then the bottom pair.
        let bits: InlineArray<8, UInt8> = [1, 2, 4, 64, 8, 16, 32, 128]
        for index in 0..<8 where pattern & bits[index] != 0 {
            box(marginX + (index / 4) * (dot + spacingX), marginY + (index % 4) * (dot + spacingY), dot, dot)
        }
    }

    func glyph() -> AtlasGlyph {
        // An empty canvas trims from the top and left through all its padding.
        guard count > 0 else {
            return .init(region: .init(), offset_x: Int32(canvasWidth + canvasWidth / 4), offset_y: Int32(verticalOffset - height / 4))
        }
        return .init(region: .init(x: 0, y: 0, width: UInt32(right - left), height: UInt32(bottom - top)),
                     offset_x: Int32(left), offset_y: Int32(height - top + verticalOffset))
    }

    func draw(into pixels: UnsafeMutableRawPointer, stride: Int) {
        if count > 1 {
            for y in 0..<(bottom - top) { memset(pixels + y * stride, 0, right - left) }
        }
        for index in 0..<count {
            let box = boxes[index]
            let origin = pixels + (box.y - top) * stride + (box.x - left)
            for y in 0..<box.height { memset(origin + y * stride, alpha, box.width) }
        }
    }
}

private nonisolated extension TerminalSpriteMask {
    // U+1CD00...U+1CDE5 in codepoint order. Bit zero is the top-left octant,
    // followed by the top-right and then each remaining pair from top to bottom.
    static let octants: InlineArray<230, UInt8> = [
        0x04, 0x06, 0x07, 0x08, 0x09, 0x0b, 0x0c, 0x0d, 0x0e, 0x10, 0x11, 0x12, 0x13, 0x15, 0x16, 0x17,
        0x18, 0x19, 0x1a, 0x1b, 0x1c, 0x1d, 0x1e, 0x1f, 0x20, 0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27,
        0x29, 0x2a, 0x2b, 0x2c, 0x2d, 0x2e, 0x2f, 0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37, 0x38,
        0x39, 0x3a, 0x3b, 0x3c, 0x3d, 0x3e, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49, 0x4a,
        0x4b, 0x4c, 0x4d, 0x4e, 0x4f, 0x51, 0x52, 0x53, 0x54, 0x56, 0x57, 0x58, 0x59, 0x5b, 0x5c, 0x5d,
        0x5e, 0x60, 0x61, 0x62, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6a, 0x6b, 0x6c, 0x6d, 0x6e,
        0x6f, 0x70, 0x71, 0x72, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a, 0x7b, 0x7c, 0x7d, 0x7e,
        0x7f, 0x81, 0x82, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89, 0x8a, 0x8b, 0x8c, 0x8d, 0x8e, 0x8f,
        0x90, 0x91, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, 0x9b, 0x9c, 0x9d, 0x9e, 0x9f,
        0xa1, 0xa2, 0xa3, 0xa4, 0xa6, 0xa7, 0xa8, 0xa9, 0xab, 0xac, 0xad, 0xae, 0xb0, 0xb1, 0xb2, 0xb3,
        0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xbb, 0xbc, 0xbd, 0xbe, 0xbf, 0xc1, 0xc2, 0xc3, 0xc4,
        0xc5, 0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xcb, 0xcc, 0xcd, 0xce, 0xcf, 0xd0, 0xd1, 0xd2, 0xd3, 0xd4,
        0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda, 0xdb, 0xdc, 0xdd, 0xde, 0xdf, 0xe0, 0xe1, 0xe2, 0xe3, 0xe4,
        0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xeb, 0xec, 0xed, 0xee, 0xef, 0xf1, 0xf2, 0xf3, 0xf4, 0xf6,
        0xf7, 0xf8, 0xf9, 0xfb, 0xfd, 0xfe
    ]

    // Round the end from the origin and the start from the opposite edge.
    // Adjacent blocks share the middle pixel when a boundary falls on a half pixel.
    static func span(_ units: Range<Int>, of divisions: Int, in size: Int) -> Range<Int> {
        let start = size - (size * (divisions - units.lowerBound) + divisions / 2) / divisions
        let end = (size * units.upperBound + divisions / 2) / divisions
        return start..<end
    }

    mutating func mosaic(pattern: Int, width: Int, rows: Int) {
        for row in 0..<rows {
            let y = Self.span(row..<(row + 1), of: rows, in: height)
            for column in 0..<2 where pattern & (1 << (2 * row + column)) != 0 {
                let x = Self.span(column..<(column + 1), of: 2, in: width)
                box(x.lowerBound, y.lowerBound, x.count, y.count)
            }
        }
    }

    mutating func separatedMosaic(pattern: Int, rows: Int) {
        let gap = max(1, canvasWidth / 12)
        let columnGap = 2 * gap + canvasWidth % 2
        let rowGap = 2 * gap + (rows == 2 ? height % 2 : height % 3 / 2)
        let width = (canvasWidth - 2 * gap - columnGap) / 2
        let usable = height - 2 * gap - (rows - 1) * rowGap
        // Floor division keeps the middle row responsible for leftover pixels
        // even when the gaps exceed the available height.
        let edgeHeight = usable >= 0 ? usable / rows : -((-usable + rows - 1) / rows)
        var y = gap
        for row in 0..<rows {
            let size = rows == 3 && row == 1 ? usable - 2 * edgeHeight : edgeHeight
            for column in 0..<2 where pattern & (1 << (2 * row + column)) != 0 {
                let x = gap + column * (width + columnGap)
                // At tiny cell sizes the two corners can reverse. Retain only
                // ink inside the padded sprite canvas, as for other sprite paths.
                clippedBox(x, y, x + width, y + size)
            }
            y += size + rowGap
        }
    }

    mutating func sixteenth(_ index: Int, width: Int) {
        let columns: Range<Int>, rows: Range<Int>
        if index < 16 {
            columns = (index % 4)..<(index % 4 + 1)
            rows = (index / 4)..<(index / 4 + 1)
        } else {
            // Four lower, left, upper and right edge strips in Unicode order.
            let lengths: InlineArray<4, Range<Int>> = [2..<4, 1..<4, 0..<3, 0..<2]
            let band = lengths[index % 4]
            switch index / 4 {
            case 4: (columns, rows) = (band, 3..<4)
            case 5: (columns, rows) = (0..<1, band)
            case 6: (columns, rows) = ((4 - band.upperBound)..<(4 - band.lowerBound), 0..<1)
            default: (columns, rows) = (3..<4, (4 - band.upperBound)..<(4 - band.lowerBound))
            }
        }
        let x = Self.span(columns, of: 4, in: width)
        let y = Self.span(rows, of: 4, in: height)
        box(x.lowerBound, y.lowerBound, x.count, y.count)
    }
}
