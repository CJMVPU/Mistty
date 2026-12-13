public typealias RasterizeSpritePath = (
    UnsafePointer<SpritePathElement>, Int, Double, UInt8
) -> Bool

nonisolated enum SpritePaint: UInt8 { case stroke, fill, innerStroke, deviceStroke, roundStroke }

nonisolated extension SpritePathElement {
    static func move(_ x: Double, _ y: Double) -> Self { .init(verb: SpritePathVerb.move, x: x, y: y, a: 0, b: 0, c: 0, d: 0) }
    static func line(_ x: Double, _ y: Double) -> Self { .init(verb: SpritePathVerb.line, x: x, y: y, a: 0, b: 0, c: 0, d: 0) }
    static func cubic(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ x3: Double, _ y3: Double) -> Self {
        .init(verb: SpritePathVerb.cubic, x: x1, y: y1, a: x2, b: y2, c: x3, d: y3)
    }
    static func arc(_ x: Double, _ y: Double, radius: Double, from start: Double, to end: Double) -> Self {
        .init(verb: SpritePathVerb.arc, x: x, y: y, a: radius, b: start, c: end, d: 0)
    }
    static var close: Self { .init(verb: SpritePathVerb.close, x: 0, y: 0, a: 0, b: 0, c: 0, d: 0) }
}

nonisolated func rasterizeGridSprite(
    _ atlas: TerminalGlyphAtlas, _ codepoint: UInt32, _ metrics: UnsafePointer<FontCellMetrics>,
    _ width: UInt32, _ glyph: UnsafeMutablePointer<AtlasGlyph>
) -> UInt8 {
    if let decoration = TerminalDecoration(rawValue: codepoint) {
        if decoration == .curly || decoration == .dotted { return 5 }
        guard width > 0 else { return 3 }
        let mask = TerminalSpriteMask(decoration: decoration, width: Int(width), metrics: metrics.pointee)
        guard mask.height > 0 else { return 4 }
        return atlas.insert(mask, glyph: &glyph.pointee).rawValue
    }
    if let diagonal = TerminalDiagonalSprite(codepoint: codepoint) {
        return diagonal.insert(into: atlas, cellWidth: Int(metrics.pointee.cell_width),
                               canvasWidth: Int(width), height: Int(metrics.pointee.cell_height),
                               thickness: Int(metrics.pointee.box_thickness), glyph: &glyph.pointee).rawValue
    }
    guard let mask = TerminalSpriteMask(codepoint: codepoint, cellWidth: Int(metrics.pointee.cell_width), canvasWidth: Int(width),
                                  height: Int(metrics.pointee.cell_height), thickness: Int(metrics.pointee.box_thickness)) else { return 5 }
    return atlas.insert(mask, glyph: &glyph.pointee).rawValue
}

public nonisolated func drawTerminalVectorGlyph(_ codepoint: UInt32, _ metrics: UnsafePointer<FontCellMetrics>,
                                                _ width: UInt32, _ pixels: UnsafeMutablePointer<UInt8>,
                                                _ rasterize: @escaping RasterizeSpritePath) -> Bool {
    if let decoration = TerminalDecoration(rawValue: codepoint) {
        return decoration.draw(width: Int(width), metrics: metrics.pointee, rasterize: rasterize)
    }
    if (0xe0b0...0xe0d4).contains(codepoint) {
        return TerminalPowerlineDrawing(width: Int(width), height: Int(metrics.pointee.cell_height),
                                        thickness: Int(metrics.pointee.box_thickness), pixels: pixels,
                                        rasterize: rasterize).draw(codepoint)
    }
    return TerminalBranchDrawing(width: Int(metrics.pointee.cell_width), height: Int(metrics.pointee.cell_height),
                          thickness: Int(metrics.pointee.box_thickness), canvasWidth: Int(width),
                          pixels: pixels, rasterize: rasterize).draw(codepoint)
}
