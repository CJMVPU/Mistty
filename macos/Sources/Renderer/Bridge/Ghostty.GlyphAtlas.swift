import GhosttyKit

public typealias AtlasRegion = ghostty_metal_region_s
public typealias AtlasGlyph = ghostty_atlas_glyph_s
typealias SpritePathElement = ghostty_sprite_path_element_s
public typealias RasterizeSpritePath = @convention(c) (
    UnsafeMutableRawPointer, UnsafePointer<ghostty_sprite_path_element_s>, Int, Double, UInt8
) -> Bool

nonisolated enum SpritePaint: UInt8 { case stroke, fill, innerStroke, deviceStroke, roundStroke }

nonisolated extension SpritePathElement {
    static func move(_ x: Double, _ y: Double) -> Self { .init(verb: GHOSTTY_SPRITE_MOVE, x: x, y: y, a: 0, b: 0, c: 0, d: 0) }
    static func line(_ x: Double, _ y: Double) -> Self { .init(verb: GHOSTTY_SPRITE_LINE, x: x, y: y, a: 0, b: 0, c: 0, d: 0) }
    static func cubic(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ x3: Double, _ y3: Double) -> Self {
        .init(verb: GHOSTTY_SPRITE_CUBIC, x: x1, y: y1, a: x2, b: y2, c: x3, d: y3)
    }
    static func arc(_ x: Double, _ y: Double, radius: Double, from start: Double, to end: Double) -> Self {
        .init(verb: GHOSTTY_SPRITE_ARC, x: x, y: y, a: radius, b: start, c: end, d: 0)
    }
    static var close: Self { .init(verb: GHOSTTY_SPRITE_CLOSE, x: 0, y: 0, a: 0, b: 0, c: 0, d: 0) }
}

nonisolated extension TerminalGlyphAtlas {
    static func borrow(_ handle: UnsafeRawPointer) -> TerminalGlyphAtlas {
        Unmanaged<Self>.fromOpaque(handle).takeUnretainedValue()
    }
}

public nonisolated func createGlyphAtlas(_ size: UInt32, _ depth: UInt8) -> UnsafeMutableRawPointer? {
    guard let atlas = TerminalGlyphAtlas(size: size, depth: Int(depth)) else { return nil }
    return Unmanaged.passRetained(atlas).toOpaque()
}

public nonisolated func releaseGlyphAtlas(_ handle: UnsafeMutableRawPointer) {
    Unmanaged<TerminalGlyphAtlas>.fromOpaque(handle).release()
}

public nonisolated func rasterizeGridSprite(_ handle: UnsafeRawPointer, _ codepoint: UInt32, _ metrics: UnsafePointer<FontCellMetrics>,
                                            _ width: UInt32, _ glyph: UnsafeMutablePointer<AtlasGlyph>) -> UInt8 {
    if let decoration = TerminalDecoration(rawValue: codepoint) {
        if decoration == .curly || decoration == .dotted { return 5 }
        guard width > 0 else { return 3 }
        let mask = TerminalSpriteMask(decoration: decoration, width: Int(width), metrics: metrics.pointee)
        guard mask.height > 0 else { return 4 }
        return TerminalGlyphAtlas.borrow(handle).insert(mask, glyph: &glyph.pointee).rawValue
    }
    if let diagonal = TerminalDiagonalSprite(codepoint: codepoint) {
        return diagonal.insert(into: TerminalGlyphAtlas.borrow(handle), cellWidth: Int(metrics.pointee.cell_width),
                               canvasWidth: Int(width), height: Int(metrics.pointee.cell_height),
                               thickness: Int(metrics.pointee.box_thickness), glyph: &glyph.pointee).rawValue
    }
    guard let mask = TerminalSpriteMask(codepoint: codepoint, cellWidth: Int(metrics.pointee.cell_width), canvasWidth: Int(width),
                                  height: Int(metrics.pointee.cell_height), thickness: Int(metrics.pointee.box_thickness)) else { return 5 }
    return TerminalGlyphAtlas.borrow(handle).insert(mask, glyph: &glyph.pointee).rawValue
}

public nonisolated func drawTerminalVectorGlyph(_ codepoint: UInt32, _ metrics: UnsafePointer<FontCellMetrics>,
                                                _ width: UInt32, _ pixels: UnsafeMutablePointer<UInt8>,
                                                _ sink: UnsafeMutableRawPointer, _ rasterize: RasterizeSpritePath) -> Bool {
    if let decoration = TerminalDecoration(rawValue: codepoint) {
        return decoration.draw(width: Int(width), metrics: metrics.pointee, sink: sink, rasterize: rasterize)
    }
    if (0xe0b0...0xe0d4).contains(codepoint) {
        return TerminalPowerlineDrawing(width: Int(width), height: Int(metrics.pointee.cell_height),
                                        thickness: Int(metrics.pointee.box_thickness), pixels: pixels,
                                        sink: sink, rasterize: rasterize).draw(codepoint)
    }
    return TerminalBranchDrawing(width: Int(metrics.pointee.cell_width), height: Int(metrics.pointee.cell_height),
                          thickness: Int(metrics.pointee.box_thickness), canvasWidth: Int(width),
                          pixels: pixels, sink: sink, rasterize: rasterize).draw(codepoint)
}
