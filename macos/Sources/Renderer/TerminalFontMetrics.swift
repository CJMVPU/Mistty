import Foundation

nonisolated extension FontFaceMetrics {
    private var lineHeight: Double { ascent - descent + line_gap }
    private var cap: Double { cap_height > 0 ? cap_height : 0.75 * ascent }
    private var ex: Double { ex_height > 0 ? ex_height : 0.75 * cap }
    private var ascii: Double { ascii_height > 0 ? ascii_height : 1.5 * cap }
    private var ideograph: Double { ic_width > 0 ? ic_width : min(ascii, 2 * cell_width) }
    private var underline: Double { underline_thickness > 0 ? underline_thickness : 0.15 * ex }
    private var strike: Double { strikethrough_thickness > 0 ? strikethrough_thickness : underline }

    func scale(relativeTo face: Self, adjustment: UInt8) -> Double {
        let values: (Double, Double)
        switch adjustment {
        case 0: return 1
        case 1 where face.ic_width == face.ideograph: values = (ideograph, face.ideograph)
        case 1...2 where face.ex_height == face.ex: values = (ex, face.ex)
        case 1...3 where face.cap_height == face.cap: values = (cap, face.cap)
        default: values = (lineHeight, face.lineHeight)
        }
        // Compare in ems, independently of the current point size of each face.
        return (values.0 * (1 / px_per_em)) / (values.1 * (1 / face.px_per_em))
    }

    func cellMetrics() -> FontCellMetrics {
        let height = lineHeight.rounded()
        let faceBaseline = line_gap / 2 - descent
        let baseline = (faceBaseline - (height - lineHeight) / 2).rounded()
        let top = height - baseline
        let underlineTop = underline_position.isNaN ? -underline : underline_position
        let strikeTop = strikethrough_position.isNaN ? (ex + strike) * 0.5 : strikethrough_position
        let underlineWidth = unsigned(max(1, ceil(underline)))
        var result = FontCellMetrics(
            cell_width: unsigned(cell_width.rounded()), cell_height: unsigned(height), cell_baseline: unsigned(baseline),
            underline_position: unsigned((top - underlineTop).rounded()), underline_thickness: underlineWidth,
            strikethrough_position: unsigned((top - strikeTop).rounded()), strikethrough_thickness: unsigned(max(1, ceil(strike))),
            overline_position: 0, overline_thickness: underlineWidth, box_thickness: underlineWidth, cursor_thickness: 3,
            cursor_height: unsigned(height), icon_height: lineHeight, icon_height_single: (2 * cap + lineHeight) / 3,
            face_width: cell_width, face_height: lineHeight, face_y: baseline - faceBaseline
        )
        result.clamp()
        return result
    }
}

private nonisolated func unsigned(_ value: Double) -> UInt32 { UInt32(max(0, min(Double(UInt32.max), value))) }
private nonisolated func signed(_ value: Double) -> Int32 { Int32(max(Double(Int32.min), min(Double(Int32.max), value))) }

nonisolated extension FontMetricModifier {
    func adjusted(_ input: Double) -> Double { percent ? input * max(0, value) : input + value }
    func adjusted(_ input: UInt32) -> UInt32 { unsigned(adjusted(Double(input)).rounded()) }
    func adjusted(_ input: Int32) -> Int32 { signed(adjusted(Double(input)).rounded()) }
}

// These values follow the font cell metric record in the internal ABI.
private enum MetricField: UInt8 {
    case cellWidth, cellHeight, baseline, underlinePosition, underlineThickness
    case strikethroughPosition, strikethroughThickness, overlinePosition, overlineThickness
    case boxThickness, cursorThickness, cursorHeight, iconHeight, singleIconHeight, faceWidth, faceHeight, faceY
}

nonisolated extension FontCellMetrics {
    fileprivate mutating func clamp() {
        cell_width = max(1, cell_width)
        cell_height = max(1, cell_height)
        underline_thickness = max(1, underline_thickness)
        strikethrough_thickness = max(1, strikethrough_thickness)
        overline_thickness = max(1, overline_thickness)
        box_thickness = max(1, box_thickness)
        cursor_thickness = max(1, cursor_thickness)
        cursor_height = max(1, cursor_height)
        icon_height = max(1, icon_height)
        icon_height_single = max(1, icon_height_single)
        face_height = max(1, face_height)
        face_width = max(1, face_width)
    }

    private mutating func resizeHeight(_ target: UInt32) {
        guard target != cell_height else { return }
        let old = Double(cell_height), half = (Double(target) - old) / 2
        let aboveCenter = face_y > (old - face_height) / 2
        let top = aboveCenter ? ceil(half) : floor(half)
        let bottom = aboveCenter ? floor(half) : ceil(half)
        cell_height = target
        cell_baseline = unsigned(Double(cell_baseline) + bottom)
        face_y += bottom
        underline_position = unsigned(Double(underline_position) + top)
        strikethrough_position = unsigned(Double(strikethrough_position) + top)
        overline_position = signed(Double(overline_position) + top)
    }

    mutating func apply(_ modifiers: UnsafeBufferPointer<FontMetricModifier>) {
        // Preserve the caller's iteration order: resizing the cell also moves
        // the baseline, overline, underline and strikethrough.
        for mod in modifiers {
            switch MetricField(rawValue: mod.field)! {
            case .cellWidth: cell_width = max(1, mod.adjusted(cell_width))
            case .cellHeight: resizeHeight(max(1, mod.adjusted(cell_height)))
            case .baseline: cell_baseline = mod.adjusted(cell_baseline)
            case .underlinePosition: underline_position = mod.adjusted(underline_position)
            case .underlineThickness: underline_thickness = mod.adjusted(underline_thickness)
            case .strikethroughPosition: strikethrough_position = mod.adjusted(strikethrough_position)
            case .strikethroughThickness: strikethrough_thickness = mod.adjusted(strikethrough_thickness)
            case .overlinePosition: overline_position = mod.adjusted(overline_position)
            case .overlineThickness: overline_thickness = mod.adjusted(overline_thickness)
            case .boxThickness: box_thickness = mod.adjusted(box_thickness)
            case .cursorThickness: cursor_thickness = mod.adjusted(cursor_thickness)
            case .cursorHeight: cursor_height = mod.adjusted(cursor_height)
            case .iconHeight:
                icon_height = mod.adjusted(icon_height)
                icon_height_single = mod.adjusted(icon_height_single)
            case .singleIconHeight: icon_height_single = mod.adjusted(icon_height_single)
            case .faceWidth: face_width = mod.adjusted(face_width)
            case .faceHeight: face_height = mod.adjusted(face_height)
            case .faceY: face_y = mod.adjusted(face_y)
            }
        }
        clamp()
    }
}
