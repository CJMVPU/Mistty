import GhosttyKit
import Metal
import Testing
@testable import Ghostty

struct TerminalGlyphGeometryTests {
    @Test func vectorGlyphCoverageIsTrimmedAndIndependentOfScratchContents() throws {
        let assets = NativeOptions.shared.catalog.fonts.pointee
        let ranges = UnsafeBufferPointer(start: assets.sprites, count: assets.sprite_count)
        var scalars = [TerminalDecoration.dotted.rawValue, TerminalDecoration.curly.rawValue]
        let atlas = try #require(TerminalGlyphAtlas(size: 1024, depth: 1))
        let handle = UnsafeRawPointer(Unmanaged.passUnretained(atlas).toOpaque())
        var metrics = FontCellMetrics()
        metrics.cell_width = 11
        metrics.cell_height = 21
        metrics.box_thickness = 2
        metrics.underline_thickness = 2
        metrics.underline_position = 18
        for width in [11, 22] {
            let stride = width + 2 * (width / 4), rows = 31
            func mask(_ scalar: UInt32, initial: UInt8) throws -> [UInt8] {
                var plane = [UInt8](repeating: initial, count: stride * rows)
                var glyph = AtlasGlyph()
                let ok = plane.withUnsafeMutableBufferPointer {
                    rasterizeVectorMask(&metrics, scalar, UInt32(width), $0.baseAddress!, $0.count, &glyph)
                }
                try #require(ok, "Codepoint \(scalar)")
                let r = glyph.region
                try #require(r.width > 0 && r.height > 0 && r.x + r.width <= stride && r.y + r.height <= rows, "Codepoint \(scalar)")
                #expect(glyph.offset_x == Int(r.x) - width / 4)
                #expect(glyph.offset_y == rows - Int(r.y) - 5)
                return plane
            }
            scalars.removeSubrange(2...)
            for range in ranges {
                for scalar in range.first...range.last where scalar != 0x1fb93 {
                    var glyph = AtlasGlyph()
                    let status = rasterizeGridSprite(handle, scalar, &metrics, UInt32(width), &glyph)
                    if status == 5 { scalars.append(scalar) } else { try #require(status == 0) }
                }
            }
            for scalar in scalars {
                let plane = try mask(scalar, initial: 0xa5)
                let clean = try mask(scalar, initial: 0)
                #expect(plane == clean)
            }
            for (a, b): (UInt32, UInt32) in [(0xe0b1, 0xe0b3), (0xe0b4, 0xe0b6), (0xe0b5, 0xe0b7), (0xe0d2, 0xe0d4)] {
                let left = try mask(a, initial: 0), right = try mask(b, initial: 0)
                for y in 0..<rows {
                    let range = y * stride..<(y + 1) * stride
                    #expect(left[range].elementsEqual(right[range].reversed()))
                }
            }
        }
    }

    typealias Instance = TerminalGlyphInstance
    typealias Geometry = TerminalGlyphGeometry

    @Test func packedInstanceMatchesCellTextVertexAttributes() {
        #expect(MemoryLayout<Instance>.stride == 32)
        #expect(MemoryLayout<Instance>.offset(of: \.atlasPosition) == 0)
        #expect(MemoryLayout<Instance>.offset(of: \.size) == 8)
        #expect(MemoryLayout<Instance>.offset(of: \.bearings) == 16)
        #expect(MemoryLayout<Instance>.offset(of: \.grid) == 20)
        #expect(MemoryLayout<Instance>.offset(of: \.color) == 24)
        #expect(MemoryLayout<Instance>.offset(of: \.atlas) == 28)
        #expect(MemoryLayout<Instance>.offset(of: \.flags) == 29)
    }

    @Test func staticAndAnimatedCursorsSelectOnlyTheirGlyphRows() {
        let cells = (0..<3_200).map { i in
            Instance(size: .init(10, 20), bearings: .init(0, 20), grid: .init(UInt16(i % 80), UInt16(i / 80)))
        }
        var geometry = Geometry()
        cells.withUnsafeBytes { bytes in
            geometry.update((0..<40).map { row in
                .init(version: 1, start: 1 + row * 80, count: 80, glyphs: bytes.baseAddress! + row * 80 * 32)
            }, cellSize: .init(10, 20), revision: 1, epoch: 1)
        }
        func cursor(row: Int) -> Geometry.Cursor {
            .init(row: row, screen: .init(1_000, 1_000), padding: .zero, bounds: .init(min: .init(20, 407), max: .init(31, 418)),
                  minShift: 0, maxShift: 0)
        }
        let block = geometry.overlay(glyphCount: 3_202, layer: .belowText, cursor: cursor(row: 20))
        #expect(block.start == 1_601 && block.count == 80)
        #expect(block.scissor?.width == 11 && block.scissor?.height == 11)
        #expect(!block.cursorSlots)
        let still = geometry.overlay(glyphCount: 3_202, layer: .none, cursor: cursor(row: 20))
        #expect(still.start == 1_601 && still.count == 80 && still.cursorSlots && still.scissor == nil)
        let hidden = geometry.overlay(glyphCount: 3_202, layer: .none, cursor: cursor(row: 65_535))
        #expect(hidden.count == 0 && hidden.cursorSlots)
        #expect(geometry.overlay(glyphCount: 3_202, layer: .aboveText, cursor: cursor(row: 20)).count == 0)
        #expect(!geometry.overlay(glyphCount: 0, layer: .none, cursor: cursor(row: 20)).cursorSlots)
    }

    @Test func overhangsAndCombiningMarksSurviveScrollingAndPackedRowMoves() {
        var geometry = Geometry()
        let cells = [Instance(size: .init(25, 40), bearings: .init(-7, 50), grid: .init(2, 2)),
                     Instance(size: .init(8, 8), bearings: .init(-12, 60), grid: .init(2, 2))]
        func overlay(_ y: Float, shift: Float = 0) -> TerminalFramePlan.Overlay {
            geometry.overlay(glyphCount: 100, layer: .belowText, cursor: .init(
                row: 0, screen: .init(1_000, 1_000), padding: .init(5, 10), bounds: .init(min: .init(13, y), max: .init(14, y + 1)),
                minShift: min(0, shift), maxShift: max(0, shift)
            ))
        }
        cells.withUnsafeBytes {
            geometry.update([.init(version: 1, start: 81, count: 2, glyphs: $0.baseAddress)], cellSize: .init(10, 20), revision: 1, epoch: 1)
        }
        #expect(overlay(10).count == 2)
        #expect(overlay(70).count == 0)
        #expect(overlay(70, shift: 30).count == 2)
        #expect(overlay(0, shift: -30).count == 2)
        // A changed packed offset needs no access to this unchanged row's glyphs.
        geometry.update([.init(version: 1, start: 21, count: 2, glyphs: nil)], cellSize: .init(10, 20), revision: 2, epoch: 1)
        #expect(overlay(10).start == 21)
        cells.withUnsafeBytes {
            geometry.update([.init(version: 1, start: 21, count: 2, glyphs: $0.baseAddress)], cellSize: .init(10, 40), revision: 2, epoch: 1)
        }
        #expect(overlay(10).count == 0)
        #expect(overlay(70).count == 2)
        // Rebuilding the slot with reused row versions invalidates old bounds.
        geometry.update([.init(version: 1, start: 21, count: 2, glyphs: nil)], cellSize: .init(10, 40), revision: 2, epoch: 2)
        #expect(overlay(70).count == 0)
    }

    @Test func scissorClipsFractionalEdgesAndRejectsInvisibleOrNonfiniteBounds() {
        let screen = Geometry.Point(100, 100)
        let clip = Geometry.clip(.init(min: .init(-3.5, -8), max: .init(11.2, 20.1)), to: screen)
        #expect(clip?.x == 0 && clip?.y == 0 && clip?.width == 12 && clip?.height == 21)
        #expect(Geometry.clip(.init(min: .init(-10, -10), max: .init(-1, -1)), to: screen) == nil)
        #expect(Geometry.clip(.init(min: .init(.nan, 0), max: .init(10, 10)), to: screen) == nil)
    }
}
