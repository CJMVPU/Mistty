// Each two-bit pair selects the weight of one stroke, starting at the top
// and continuing clockwise. Entries drawn as dashes, arcs or diagonals are zero.
nonisolated private let boxStrokes: InlineArray<128, UInt8> = [
    0x44, 0x88, 0x11, 0x22, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x14, 0x18, 0x24, 0x28,
    0x50, 0x90, 0x60, 0xa0, 0x05, 0x09, 0x06, 0x0a, 0x41, 0x81, 0x42, 0x82, 0x15, 0x19, 0x16, 0x25,
    0x26, 0x1a, 0x29, 0x2a, 0x51, 0x91, 0x52, 0x61, 0x62, 0x92, 0xa1, 0xa2, 0x54, 0x94, 0x58, 0x98,
    0x64, 0xa4, 0x68, 0xa8, 0x45, 0x85, 0x49, 0x89, 0x46, 0x86, 0x4a, 0x8a, 0x55, 0x95, 0x59, 0x99,
    0x56, 0x65, 0x66, 0x96, 0x5a, 0xa5, 0x69, 0x9a, 0xa9, 0xa6, 0x6a, 0xaa, 0x00, 0x00, 0x00, 0x00,
    0xcc, 0x33, 0x1c, 0x34, 0x3c, 0xd0, 0x70, 0xf0, 0x0d, 0x07, 0x0f, 0xc1, 0x43, 0xc3, 0x1d, 0x37,
    0x3f, 0xd1, 0x73, 0xf3, 0xdc, 0x74, 0xfc, 0xcd, 0x47, 0xcf, 0xdd, 0x77, 0xff, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x40, 0x01, 0x04, 0x10, 0x80, 0x02, 0x08, 0x20, 0x48, 0x21, 0x84, 0x12
]

private nonisolated enum Stroke: UInt8 {
    case none, light, heavy, double
}

/// Cross sections for strokes on one axis. Opposing doubled strokes stop at
/// the near edge of the perpendicular line so the center stays hollow.
private nonisolated struct StrokeAxis {
    let light: Range<Int>, heavy: Range<Int>, double: Range<Int>

    init(_ size: Int, _ thickness: Int) {
        let thinStart = max(0, size - thickness) / 2
        let thickStart = max(0, size - 2 * thickness) / 2
        light = thinStart..<(thinStart + thickness)
        heavy = thickStart..<(thickStart + 2 * thickness)
        double = max(0, thinStart - thickness)..<(thinStart + 2 * thickness)
    }

    func join(_ first: Stroke, _ second: Stroke, mirrored: Bool) -> (end: Int, start: Int) {
        if first == .heavy || second == .heavy { return (heavy.upperBound, heavy.lowerBound) }
        if first == second && first != .none && !mirrored { return (light.lowerBound, light.upperBound) }
        let edges = first == .double || second == .double ? double : light
        return (edges.upperBound, edges.lowerBound)
    }
}

nonisolated extension TerminalSpriteMask {
    mutating func drawBoxCharacter(_ codepoint: UInt32, width: Int, thickness: Int) {
        if codepoint > 0x257f {
            legacyBox(codepoint, width: width, thickness: thickness)
        } else if (0x2504...0x250b).contains(codepoint) || (0x254c...0x254f).contains(codepoint) {
            dashedBox(codepoint, width: width, thickness: thickness)
        } else {
            junction(boxStrokes[Int(codepoint - 0x2500)], width: width, thickness: thickness)
        }
    }

    private mutating func junction(_ pattern: UInt8, width: Int, thickness: Int) {
        let up = Stroke(rawValue: pattern & 3)!, right = Stroke(rawValue: (pattern >> 2) & 3)!
        let down = Stroke(rawValue: (pattern >> 4) & 3)!, left = Stroke(rawValue: pattern >> 6)!
        let x = StrokeAxis(width, thickness), y = StrokeAxis(height, thickness)
        let vertical = y.join(left, right, mirrored: up == down)
        let horizontal = x.join(up, down, mirrored: left == right)
        stroke(up, axis: x, edge: 0, join: vertical.end, vertical: true,
               doubleEnds: (left == .double ? y.light.lowerBound : vertical.end,
                            right == .double ? y.light.lowerBound : vertical.end))
        stroke(down, axis: x, edge: height, join: vertical.start, vertical: true,
               doubleEnds: (left == .double ? y.light.upperBound : vertical.start,
                            right == .double ? y.light.upperBound : vertical.start))
        stroke(left, axis: y, edge: 0, join: horizontal.end, vertical: false,
               doubleEnds: (up == .double ? x.light.lowerBound : horizontal.end,
                            down == .double ? x.light.lowerBound : horizontal.end))
        stroke(right, axis: y, edge: width, join: horizontal.start, vertical: false,
               doubleEnds: (up == .double ? x.light.upperBound : horizontal.start,
                            down == .double ? x.light.upperBound : horizontal.start))
    }

    private mutating func stroke(_ style: Stroke, axis: StrokeAxis, edge: Int, join: Int, vertical: Bool,
                                 doubleEnds: (Int, Int)) {
        switch style {
        case .none: break
        case .light, .heavy:
            let span = style == .light ? axis.light : axis.heavy
            line(edge, join, across: span, vertical: vertical)
        case .double:
            line(edge, doubleEnds.0, across: axis.double.lowerBound..<axis.light.lowerBound, vertical: vertical)
            line(edge, doubleEnds.1, across: axis.light.upperBound..<axis.double.upperBound, vertical: vertical)
        }
    }

    private mutating func line(_ start: Int, _ end: Int, across span: Range<Int>, vertical: Bool) {
        if vertical {
            clippedBox(span.lowerBound, start, span.upperBound, end)
        } else {
            clippedBox(start, span.lowerBound, end, span.upperBound)
        }
    }

    private mutating func dashedBox(_ cp: UInt32, width: Int, thickness: Int) {
        let vertical = cp & 2 != 0
        let count = cp >= 0x254c ? 2 : cp >= 0x2508 ? 4 : 3
        let length = vertical ? height : width, cross = vertical ? width : height
        if length < 2 * count {
            let start = max(0, cross - thickness) / 2
            line(0, length, across: start..<(start + thickness), vertical: vertical)
            return
        }
        let weight = cp & 1 == 0 ? thickness : 2 * thickness
        let desiredGap = count == 2 ? (cp == 0x254c ? thickness : 2 * thickness) : max(4, thickness)
        let gap = min(desiredGap, length / (2 * count))
        let available = length - count * gap
        let start = max(0, cross - weight) / 2
        var position = vertical ? 0 : gap / 2
        for index in 0..<count {
            let end = position + available / count + (index < available % count ? 1 : 0)
            line(position, end, across: start..<(start + weight), vertical: vertical)
            position = end + gap
        }
    }

    private mutating func legacyBox(_ cp: UInt32, width: Int, thickness: Int) {
        switch cp {
        case 0x1fbaf: junction(0x66, width: width, thickness: thickness)
        case 0x1cc1b...0x1cc1e:
            let upper = cp == 0x1cc1b || cp == 0x1cc1d
            if cp <= 0x1cc1c {
                junction(0x44, width: width, thickness: thickness)
                clippedBox(canvasWidth - thickness, upper ? 0 : height / 2, canvasWidth, upper ? height / 2 : height)
            } else {
                clippedBox(0, upper ? 0 : height - thickness, canvasWidth, upper ? thickness : height)
                clippedBox(0, upper ? 0 : height / 2, thickness, upper ? height / 2 : height)
            }
        default:
            junction(0x11, width: width, thickness: thickness)
            let upper = cp.isMultiple(of: 2), left = cp >= 0x1ce18
            clippedBox(left ? 0 : canvasWidth / 2, upper ? 0 : height - thickness,
                       left ? canvasWidth / 2 : canvasWidth, upper ? thickness : height)
        }
    }
}
