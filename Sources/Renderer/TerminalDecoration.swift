import Darwin

/// Private glyph IDs follow the terminal's sprite enum above Unicode.
nonisolated enum TerminalDecoration: UInt32 {
    case underline = 0x20_0000, doubleUnderline, dotted, dashed, curly
    case strike, overline, block, hollow, bar, cursorUnderline

    func draw(width: Int, metrics: FontCellMetrics, sink: UnsafeMutableRawPointer, rasterize: @escaping RasterizeSpritePath) -> Bool {
        let w = Double(width), height = Double(metrics.cell_height)
        let thickness = Double(metrics.underline_thickness), position = Double(metrics.underline_position)
        let bottom = height + Double(metrics.cell_height / 4)
        switch self {
        case .curly:
            let amplitude = w / Double.pi, center = 0.5 * w
            let top = min(position, bottom - amplitude - thickness), low = top + amplitude
            let path: InlineArray<3, SpritePathElement> = [
                .move(0, low), .cubic(center * 0.4, low, center - center * 0.4, top, center, top),
                .cubic(center + center * 0.4, top, w - center * 0.4, low, w, low)
            ]
            return path.span.withUnsafeBufferPointer { rasterize(sink, $0.baseAddress!, 3, thickness, SpritePaint.roundStroke.rawValue) }
        case .dotted:
            let radius = 0.5.squareRoot() * thickness
            let count = Int(max(1, min(ceil(w / (4 * radius)), floor(w / (3 * radius)), floor(w / (2 * radius + 1)))))
            let spacing = w / Double(count), y = min(position + 0.5 * thickness, bottom - ceil(radius))
            func fill(_ elements: UnsafeMutableBufferPointer<SpritePathElement>) -> Bool {
                var x = spacing / 2
                for index in 0..<count {
                    elements[index * 2] = .arc(x, y, radius: radius, from: 0, to: 2 * .pi)
                    elements[index * 2 + 1] = .close
                    x += spacing
                }
                return rasterize(sink, elements.baseAddress!, count * 2, thickness, SpritePaint.fill.rawValue)
            }
            if count <= 16 {
                return withUnsafeTemporaryAllocation(of: SpritePathElement.self, capacity: 32, fill)
            }
            guard let raw = calloc(count * 2, MemoryLayout<SpritePathElement>.stride) else { return false }
            defer { free(raw) }
            return fill(.init(start: raw.bindMemory(to: SpritePathElement.self, capacity: count * 2), count: count * 2))
        default: preconditionFailure("Expected a path decoration")
        }
    }
}

nonisolated extension TerminalSpriteMask {
    init(decoration: TerminalDecoration, width: Int, metrics: FontCellMetrics) {
        canvasWidth = width
        let cellHeight = Int(metrics.cell_height), stroke = Int(metrics.cursor_thickness)
        switch decoration {
        case .block, .hollow, .bar: height = Int(metrics.cursor_height)
        default: height = cellHeight
        }
        verticalOffset = (cellHeight - height) / 2
        let line = Int(metrics.underline_thickness), bottom = height + height / 4
        let underline = min(Int(metrics.underline_position), max(0, bottom - line))
        switch decoration {
        case .block:
            clippedBox(0, 0, width, height)
        case .hollow:
            let x = min(width, stroke), y = min(height, stroke)
            clippedBox(0, 0, width, y)
            clippedBox(0, height - y, width, height)
            clippedBox(0, 0, x, height)
            clippedBox(width - x, 0, width, height)
        case .bar:
            let x = -(stroke + 1) / 2
            clippedBox(x, 0, x + stroke, height)
        case .cursorUnderline, .underline:
            clippedBox(0, underline, width, underline + (decoration == .cursorUnderline ? stroke : line))
        case .doubleUnderline:
            let y = min(Int(metrics.underline_position), max(0, bottom - 2 * line))
            let first = max(0, y - line)
            clippedBox(0, first, width, first + line)
            clippedBox(0, y + line, width, y + 2 * line)
        case .dashed:
            let dash = width / 3 + 1
            for x in stride(from: 0, through: width, by: 2 * dash) { clippedBox(x, underline, x + dash, underline + line) }
        case .strike:
            let y = Int(metrics.strikethrough_position)
            clippedBox(0, y, width, y + Int(metrics.strikethrough_thickness))
        case .overline:
            let y = max(Int(metrics.overline_position), -(height / 4))
            clippedBox(0, y, width, y + Int(metrics.overline_thickness))
        case .dotted, .curly: preconditionFailure("Expected a rectangular decoration")
        }
    }
}
