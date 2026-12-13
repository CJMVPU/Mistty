import CoreGraphics
import CoreText
import Darwin

private nonisolated enum GlyphBitmap {
    static let graySpace = CGColorSpace(name: CGColorSpace.linearGray)
    static let colorSpace = CGColorSpace(name: CGColorSpace.displayP3)
}

// This cold-path ABI passes scalar options directly, independent of Swift struct layout.
// AtlasFull leaves the cache untouched so it can grow the plane and retry.
// swiftlint:disable:next function_parameter_count
nonisolated func rasterizeCoreTextGlyph(
    _ owner: UnsafeRawPointer, _ glyphID: UInt16, _ thicken: Bool, _ strength: UInt8, _ atlasHandle: UnsafeRawPointer,
    _ rawGrid: UnsafePointer<FontCellMetrics>, _ scalar: UInt32, _ placement: UInt8, _ columns: UInt8,
    _ output: UnsafeMutablePointer<AtlasGlyph>
) -> UInt8 {
    let atlas = TerminalGlyphAtlas.borrow(atlasHandle)
    output.pointee = AtlasGlyph()
    let face = Unmanaged<CoreTextRasterFace>.fromOpaque(owner).takeUnretainedValue()
    let font = face.font, boldWidth = face.boldWidth
    let isColor = face.colors?.contains(glyphID) == true
    let bitmap = isColor && face.colors?.bitmap == true
    var glyph = CGGlyph(glyphID)
    var ink = CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyph, nil, 1)
    if !bitmap && boldWidth >= 0 {
        ink.origin.x -= boldWidth / 2
        ink.origin.y -= boldWidth / 2
        ink.size.width += boldWidth
        ink.size.height += boldWidth
    }
    guard ink.size.width >= 0.25, ink.size.height >= 0.25 else { return 0 }

    let depth = isColor ? 4 : 1
    guard atlas.depth == depth else { return 1 }
    let grid = rawGrid.pointee
    let cellWidth = Double(grid.cell_width), cellHeight = Double(grid.cell_height)
    let rule = TerminalGlyphLayout.rule(scalar: scalar, source: placement)
    var bounds = ink
    bounds.origin.y += Double(grid.cell_baseline)
    if let rule { bounds = rule.place(bounds, in: grid, columns: Int(columns)) }
    if rule?.size != .stretch {
        let dx = (cellWidth - grid.face_width) / 2
        bounds.origin.x += dx
        if dx < 0 { bounds.origin.x -= dx.rounded(.towardZero) }
    }
    if bitmap {
        // Round both edges independently to keep embedded bitmap strikes sharp.
        bounds.size.width = cellWidth - (cellWidth - bounds.size.width - bounds.origin.x).rounded() - bounds.origin.x.rounded()
        bounds.size.height = cellHeight - (cellHeight - bounds.size.height - bounds.origin.y).rounded() - bounds.origin.y.rounded()
        bounds.origin.x.round()
        bounds.origin.y.round()
    }

    let padding = thicken && !bitmap ? 1 : 0
    let left = floor(bounds.origin.x)
    let bottom = floor(bounds.origin.y)
    let fracX = bounds.origin.x - left
    let fracY = bounds.origin.y - bottom
    let width = Int(ceil(bounds.size.width + fracX)) + 2 * padding
    let height = Int(ceil(bounds.size.height + fracY)) + 2 * padding
    let format = isColor
        ? CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        : CGImageAlphaInfo.alphaOnly.rawValue
    guard let space = isColor ? GlyphBitmap.colorSpace : GlyphBitmap.graySpace,
          let bytes = calloc(height, width * depth) else { return 2 }
    defer { free(bytes) }
    guard let context = CGContext(data: bytes, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: width * depth, space: space, bitmapInfo: format) else { return 2 }
    context.setAllowsFontSmoothing(true)
    context.setShouldSmoothFonts(thicken)
    context.setAllowsFontSubpixelPositioning(true)
    context.setShouldSubpixelPositionFonts(true)
    context.setAllowsFontSubpixelQuantization(false)
    context.setShouldSubpixelQuantizeFonts(false)
    context.setAllowsAntialiasing(true)
    context.setShouldAntialias(true)
    if isColor {
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 1)
    } else {
        let gray = Double(strength) / 255
        context.setFillColor(gray: gray, alpha: 1)
        context.setStrokeColor(gray: gray, alpha: 1)
    }
    if boldWidth >= 0 {
        context.setTextDrawingMode(.fillStroke)
        context.setLineWidth(boldWidth)
    }
    context.translateBy(x: fracX + Double(padding), y: fracY + Double(padding))
    context.scaleBy(x: bounds.size.width / ink.size.width, y: bounds.size.height / ink.size.height)
    var origin = CGPoint(x: -ink.origin.x, y: -ink.origin.y)
    CTFontDrawGlyphs(font, &glyph, &origin, 1, context)
    return withExtendedLifetime(context) {
        var region = AtlasRegion(x: 0, y: 0, width: UInt32(width), height: UInt32(height))
        switch atlas.insert(&region, source: bytes, stride: width * depth) {
        case .full: return 3
        case .outOfMemory: return 2
        case .ok:
            output.pointee = .init(region: region, offset_x: Int32(left) - Int32(padding),
                                   offset_y: Int32(bottom) - Int32(padding) + Int32(height))
            return 0
        }
    }
}
