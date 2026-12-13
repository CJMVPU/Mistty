import CoreText
import Foundation

/// One loaded face shared by collection lookup, shaping and glyph drawing.
nonisolated final class CoreTextRasterFace {
    let font: CTFont
    let colors: CoreTextGlyphColors?
    let boldWidth: Double

    init?(font: CTFont, boldWidth: Double = -1) {
        self.font = font
        self.boldWidth = boldWidth
        if CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs) {
            guard let colors = CoreTextGlyphColors(font) else { return nil }
            self.colors = colors
        } else {
            colors = nil
        }
    }

    static func sized(_ font: CTFont, size: RasterFontSize, bold: Bool = false) -> CoreTextRasterFace? {
        let pixels = size.points * Float(size.ydpi) / 72
        return CoreTextRasterFace(font: CTFontCreateCopyWithAttributes(font, CGFloat(pixels), nil, nil),
                                  boldWidth: bold ? stroke(size.points) : -1)
    }

    func styled(_ style: CoreTextFontCollection.Style, points: Float) -> CoreTextRasterFace? {
        let bold = boldWidth >= 0 || style == .bold || style == .boldItalic
        return CoreTextRasterFace(font: CoreTextFontCollection.styledCopy(font, style: style),
                                  boldWidth: bold ? Self.stroke(points) : -1)
    }

    func varying(_ axes: UnsafeBufferPointer<RasterFontAxis>) -> CoreTextRasterFace? {
        var descriptor = CTFontCopyFontDescriptor(font)
        for axis in axes {
            descriptor = CTFontDescriptorCreateCopyWithVariation(descriptor, NSNumber(value: Int32(bitPattern: axis.id)), axis.value)
        }
        return CoreTextRasterFace(font: CTFontCreateCopyWithAttributes(font, 0, nil, descriptor), boldWidth: boldWidth)
    }

    private static func stroke(_ points: Float) -> Double { max(1, Double(points) / 14) }
}
