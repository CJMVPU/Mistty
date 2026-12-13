import CoreText
import GhosttyKit
import Metal
import simd
import Testing
@testable import Ghostty

@Suite(.enabled(if: try MetalTestSupport.metal4Available(), "Requires a Metal 4 GPU"))
struct TerminalGlyphOffscreenTests {
    // The cell-text MSL reads this prefix; padding, cursor and blending options are zero.
    private struct UniformPrefix {
        var projection: simd_float4x4
        var screen: SIMD2<Float>
        var origin: SIMD2<Float> = .zero
        var cell: SIMD2<Float>
        var grid: SIMD2<UInt16>
    }

    @Test(arguments: [1, 2])
    func nativeGlyphMaskSurvivesOffscreenCellDraw(columns: UInt8) throws {
        let base = CTFontCreateWithName("Menlo" as CFString, 24, nil)
        let font = CTFontCreateForString(base, "♥" as CFString, CFRange(location: 0, length: 1))
        var scalar: UniChar = 0x2665
        var glyph = CGGlyph()
        try #require(CTFontGetGlyphsForCharacters(font, &scalar, &glyph, 1))
        // A larger fallback face exercises different single- and double-cell masks.
        let gridFont = CTFontCreateCopyWithAttributes(base, 15, nil, nil)
        var metrics = CoreTextFontMetrics.measure(gridFont).cellMetrics()
        let side = 64
        let atlas = try #require(createGlyphAtlas(UInt32(side), 1))
        let owner = TerminalGlyphAtlas.borrow(atlas)
        let plane = owner.pixelPlane
        defer { releaseGlyphAtlas(atlas) }
        var packed = AtlasGlyph()
        let face = try #require(CoreTextRasterFace(font: font))
        let status = withExtendedLifetime(face) { rasterizeCoreTextGlyph(Unmanaged.passUnretained(face).toOpaque(), glyph,
                                            false, 255, atlas, &metrics, UInt32(scalar),
                                            TerminalGlyphLayout.Source.symbol.rawValue, columns, &packed) }
        try #require(status == 0 && owner.version > 1)
        try expectCoverage(packed, metrics: metrics, plane: plane, side: side)
    }

    @Test(arguments: [UInt32(0x2592), 0x259a, 0x28a5, 0x1cc28, 0x1cd8d, 0x1ce7a, 0x1ceac, 0x1fb34,
                      0x2500, 0x2509, 0x254e, 0x256c, 0x2571, 0x2572, 0x2573, 0xe0b9, 0xe0bb, 0xe0bd, 0xe0bf, 0x1fbbd, 0x257e, 0x1cc1b, 0x1ce19, 0x1fbaf])
    func proceduralSpriteSurvivesOffscreenCellDraw(codepoint: UInt32) throws {
        let side = 64
        let atlas = try #require(createGlyphAtlas(UInt32(side), 1))
        let owner = TerminalGlyphAtlas.borrow(atlas)
        let plane = owner.pixelPlane
        defer { releaseGlyphAtlas(atlas) }
        var metrics = FontCellMetrics()
        metrics.cell_width = 11
        metrics.cell_height = 21
        metrics.box_thickness = 2
        var packed = AtlasGlyph()
        let status = rasterizeGridSprite(atlas, codepoint, &metrics, 2 * metrics.cell_width, &packed)
        try #require(status == 0 && owner.version == 2)
        try expectCoverage(packed, metrics: metrics, plane: plane, side: side)
    }

    @Test(arguments: [false, true])
    func crossedDiagonalsPreserveAntialiasingAndBearings(inverted: Bool) throws {
        let side = 16
        let atlas = try #require(createGlyphAtlas(UInt32(side), 1))
        let owner = TerminalGlyphAtlas.borrow(atlas)
        let plane = owner.pixelPlane
        defer { releaseGlyphAtlas(atlas) }
        var metrics = FontCellMetrics()
        metrics.cell_width = 3
        metrics.cell_height = 5
        metrics.box_thickness = 2
        var packed = AtlasGlyph()
        let status = rasterizeGridSprite(atlas, inverted ? 0x1fbbd : 0x2573, &metrics, 6, &packed)
        try #require(status == 0)
        // Reference coverage from the original padded alpha8 canvas.
        let expected: [[UInt8]] = inverted ? [
            [0, 64, 0, 32, 255, 255], [0, 1, 0, 192, 255, 255], [25, 0, 25, 255, 255, 255],
            [0, 1, 0, 192, 255, 255], [0, 64, 0, 32, 255, 255],
        ] : [
            [95, 207, 0, 207, 95], [223, 255, 191, 255, 223], [63, 255, 254, 255, 63], [0, 230, 255, 230, 0],
            [63, 255, 254, 255, 63], [223, 255, 191, 255, 223], [95, 207, 0, 207, 95],
        ]
        #expect(packed.offset_x == (inverted ? 0 : -1))
        #expect(packed.offset_y == (inverted ? 5 : 6))
        try #require(Int(packed.region.width) == expected[0].count && Int(packed.region.height) == expected.count)
        for (y, row) in expected.enumerated() {
            let start = (Int(packed.region.y) + y) * side + Int(packed.region.x)
            #expect(Array(plane[start..<(start + row.count)]) == row)
        }
    }

    private func expectCoverage(_ packed: AtlasGlyph, metrics: FontCellMetrics, plane: UnsafeRawBufferPointer, side: Int) throws {
        let region = packed.region
        let glyphWidth = Int(region.width), glyphHeight = Int(region.height)
        try #require(glyphWidth > 0 && glyphHeight > 0)
        let width = 4 * Int(metrics.cell_width), height = 2 * Int(metrics.cell_height)
        let targets = try #require(TerminalSnapshotRenderer().prepare(width: UInt32(width), height: UInt32(height),
                                                                      format: .bgra8Unorm, limit: 0))
        let device = targets.queue.device
        let pipelines = try TerminalPipelines(device: device, format: .bgra8Unorm)
        let slot = try #require(TerminalFrameSlot(device: device))
        let texture = try #require(TerminalGPUResources.makeTexture(device: device, kind: .glyphMask, width: side, height: side,
                                                                    pixels: plane))
        let size = SIMD2<Float>(Float(width), Float(height))
        let cell = SIMD2<Float>(Float(metrics.cell_width), Float(metrics.cell_height))
        let projection = simd_float4x4(columns: (SIMD4(2 / size.x, 0, 0, 0), SIMD4(0, -2 / size.y, 0, 0),
                                                  SIMD4(0, 0, 1, 0), SIMD4(-1, 1, 0, 1)))
        var prefix = UniformPrefix(projection: projection, screen: size, cell: cell, grid: SIMD2(4, 2))
        let uniforms = try #require(device.makeBuffer(length: 4096, options: .storageModeShared))
        memset(uniforms.contents(), 0, uniforms.length)
        withUnsafeBytes(of: &prefix) { uniforms.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        var glyphInstance = TerminalGlyphInstance(atlasPosition: SIMD2(region.x, region.y), size: SIMD2(region.width, region.height),
                                                  bearings: SIMD2(Int16(packed.offset_x), Int16(packed.offset_y)),
                                                  grid: SIMD2(1, 0), color: SIMD4(repeating: 255))
        let versions: [UInt64] = [1, 1]
        let colors = [UInt32](repeating: 0, count: 8)
        let uploaded = withUnsafePointer(to: &glyphInstance) { glyph in
            let sources: [ghostty_metal_glyph_row_s] = [.init(glyphs: glyph, len: 1), .init()]
            return sources.withUnsafeBufferPointer { rows in
                versions.withUnsafeBufferPointer { versions in
                    colors.withUnsafeBytes { bytes in
                        slot.cells.update(.init(rows: rows.baseAddress, versions: versions.baseAddress, backgrounds: bytes.baseAddress,
                                                cursor_before: nil, cursor_after: nil, row_count: 2, columns: 4, glyph_count: 3,
                                                revision: 1, row_generation: 1, background_revision: 1, invalidate: false), cell: cell)
                    }
                }
            }
        }
        try #require(uploaded == 32 + 3 * TerminalPipelines.glyphStride)
        slot.begin()
        let pass = try #require(slot.renderPass(target: targets.target, clear: true, viewport: nil, clip: nil))
        pass.draw(.init(pipeline: pipelines.cellText, uniforms: uniforms, instances: slot.cells.glyphs, backgrounds: slot.cells.backgrounds,
                        texture0: texture, texture1: texture, offset: UInt64(TerminalPipelines.glyphStride), quad: true))
        pass.encoder.endEncoding()
        let completed = slot.submit(to: targets.queue, snapshot: true, acquired: { _ in }, completed: { _, _, _ in })
        try #require(completed)

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes {
            targets.target.getBytes($0.baseAddress!, bytesPerRow: width * 4,
                                    from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        let left = Int(metrics.cell_width) + Int(packed.offset_x)
        let top = Int(metrics.cell_height) - Int(packed.offset_y)
        try #require(left >= 0 && left + glyphWidth <= width)
        var expected = [UInt8](repeating: 0, count: width * height)
        // Diagonal strokes can extend above the first viewport row.
        for row in 0..<glyphHeight where (0..<height).contains(top + row) {
            let start = (top + row) * width + left
            let source = (Int(region.y) + row) * side + Int(region.x)
            expected.replaceSubrange(start..<start + glyphWidth, with: plane[source..<source + glyphWidth])
        }
        let coverage = stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
        try #require(expected.contains { $0 > 0 })
        #expect(coverage == expected)
    }
}
