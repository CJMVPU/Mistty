import Foundation
import GhosttyKit
import Testing
@testable import Ghostty

struct TerminalRowComposerTests {
    @Test nonisolated func paletteBoldOverridesAndCursorAreResolvedBeforeSelection() {
        var colors = [UInt32](repeating: 0, count: 256)
        colors[2] = 0xaa11_2233
        colors[10] = 0xbb44_5566
        let word = UInt64(65 << 2) | UInt64(1 << 26)
        var style = [UInt32](repeating: 0, count: 7)
        style[0] = 2
        style[1] = 1
        style[4] = 0x123456
        style[5] = 2
        style[6] = 1 | 16 | (3 << 8)
        colors.withUnsafeBufferPointer { palette in
            withUnsafePointer(to: word) { words in
                style.withUnsafeBytes { bytes in
                    var source = RenderRowSource()
                    source.words = words
                    source.styles = bytes.baseAddress
                    let value = TerminalRowStyle(source, column: 0)
                    var batch = CellBatch()
                    batch.palette = palette.baseAddress
                    batch.bold = 0x55_6677
                    let cell = value.cell(batch, marked: false, link: true)
                    #expect(cell.foreground == 0x44_5566 && cell.codepoint == 65)
                    #expect(!cell.explicit_background && cell.inverse && cell.link)
                    #expect(cell.underline_color == 0x12_3456 && cell.underline == 3)
                    batch.bold = TerminalRowPaint.defaultColor
                    batch.cursor_word = (2 << 2) | 2 | (2 << 42)
                    batch.cursor_x = 4
                    batch.cursor.viewport_tail = true
                    batch.cursor.color = TerminalRowPaint.cellForeground
                    batch.cursor.text = TerminalRowPaint.cellBackground
                    batch.cursor.override_color = TerminalRowPaint.defaultColor
                    batch.paint.defaults.background = 0x77_8899
                    let overlay = value.cursor(batch)
                    #expect(overlay.glyph_column == 3 && overlay.text_column == 3)
                    #expect(overlay.glyph_width == 2 && overlay.wide_text)
                    #expect(overlay.glyph_color == 0xff11_2233 && overlay.text_color == 0xff11_2233)
                }
            }
        }
    }

    @MainActor @Test func coldGlyphGrowthAndOrderedFeatureChangesKeepTheGrid() throws {
        let config = try #require(Ghostty.ConfigHandle.load(data: Data("font-family = Menlo".utf8),
                                                           source: URL(fileURLWithPath: "/tmp/row-features")))
        let raw = try #require(config.storage.allocation.font_plan)
        let faces = ConfiguredFontFaces(Unmanaged<FontGridPlan>.fromOpaque(raw).takeUnretainedValue(),
                                        size: .init(points: 13, xdpi: 96, ydpi: 96))
        try faces.populate()
        let resources = try #require(FontRasterResources(atlasSize: 8))
        let service = CoreTextReleaseQueue()
        defer { service.close() }
        var grid = resources.grid(faces: Unmanaged.passUnretained(faces).toOpaque(),
                                  releases: Unmanaged.passUnretained(service).toOpaque(), metrics: faces.metrics)
        defer { withExtendedLifetime((faces, resources)) {} }
        try withUnsafePointer(to: &grid) { pointer in
            let rows = TerminalCellRows()
            let first = OpenTypeFeature(tag: "calt", value: 0)
            let second = OpenTypeFeature(tag: "calt", value: 1)
            rows.configure(grid: pointer, features: [first, second])
            let original = try #require(rows.composer)
            rows.configure(grid: pointer, features: [first, second])
            #expect(rows.composer === original)
            var batch = CellBatch()
            batch.grid = pointer
            let raster = TerminalFontRaster(batch)
            // A failed first growth may still be too small for the whole block.
            // It must not publish a partial cache entry.
            let failed = raster.decoration(.block, width: 2)
            #expect(failed == nil && resources.glyphs.used == 0)
            let ready = try #require(raster.decoration(.block, width: 2))
            #expect(resources.grayscale.size == 32 && resources.glyphs.used == 1)
            rows.configure(grid: pointer, features: [second, first])
            #expect(rows.composer !== original)
            let cached = try #require(raster.decoration(.block, width: 2))
            #expect(ready.atlas_x == cached.atlas_x && ready.atlas_y == cached.atlas_y && resources.glyphs.used == 1)
            let text = try #require(raster.character(65, width: 0, preedit: true))
            #expect(text.width > 0 && !text.color && resources.glyphs.used == 2)
        }
    }
}
