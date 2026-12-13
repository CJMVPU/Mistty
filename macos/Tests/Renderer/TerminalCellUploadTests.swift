import GhosttyKit
import Metal
import Testing
@testable import Ghostty

@Suite(.enabled(if: try MetalTestSupport.metal4Available(), "Requires a Metal 4 GPU"))
struct TerminalCellUploadTests {
    /// Contiguous fixture storage makes it possible to resize rows and move
    /// combining glyphs while checking each slot against an independent full pack.
    private nonisolated final class Grid {
        let columns: Int, height: Int
        let sources: UnsafeMutableBufferPointer<ghostty_metal_glyph_row_s>
        let versions: UnsafeMutableBufferPointer<UInt64>
        let colors: UnsafeMutableBufferPointer<UInt32>
        let glyphs: UnsafeMutableBufferPointer<TerminalGlyphInstance>
        let cursor: UnsafeMutablePointer<TerminalGlyphInstance>
        var revision: UInt64 = 1
        var backgroundRevision: UInt64 = 1
        var generation: UInt64 = 1
        var before = false, after = false

        init(columns: Int, height: Int) {
            self.columns = columns
            self.height = height
            sources = .allocate(capacity: height)
            versions = .allocate(capacity: height)
            colors = .allocate(capacity: columns * height)
            glyphs = .allocate(capacity: (columns + 2) * height)
            cursor = .allocate(capacity: 1)
            sources.initialize(repeating: .init())
            versions.initialize(repeating: 1)
            colors.initialize(repeating: 0xFF123456)
            glyphs.initialize(repeating: .init())
            cursor.initialize(to: .init(color: .init(repeating: 255)))
            for row in 0..<height {
                let start = row * (columns + 2)
                sources[row] = .init(glyphs: UnsafeRawPointer(glyphs.baseAddress! + start), len: columns)
                for x in 0..<columns + 2 {
                    glyphs[start + x] = .init(grid: .init(UInt16(x), UInt16(row)), color: .init(repeating: 255))
                }
            }
        }

        deinit {
            sources.deinitialize(); sources.deallocate()
            versions.deinitialize(); versions.deallocate()
            colors.deinitialize(); colors.deallocate()
            glyphs.deinitialize(); glyphs.deallocate()
            cursor.deinitialize(count: 1); cursor.deallocate()
        }

        func input() -> CellUploadInput {
            .init(rows: sources.baseAddress, versions: versions.baseAddress, backgrounds: colors.baseAddress,
                  cursor_before: before ? UnsafeRawPointer(cursor) : nil, cursor_after: after ? UnsafeRawPointer(cursor) : nil,
                  row_count: height, columns: columns, glyph_count: sources.reduce(2) { $0 + $1.len },
                  revision: revision, row_generation: generation, background_revision: backgroundRevision, invalidate: false)
        }

        func edit(_ y: Int, length: Int, value: UInt8) {
            revision += 1
            backgroundRevision += 1
            generation += 1
            sources[y].len = length
            versions[y] = backgroundRevision
            colors[y * columns] = UInt32(value)
            glyphs[y * (columns + 2)].color.x = value
        }

        func matches(_ slot: TerminalCellUpload) -> Bool {
            let dst = slot.glyphs.contents()
            var offset = 0
            func next() -> TerminalGlyphInstance {
                defer { offset += 1 }
                return (dst + offset * MemoryLayout<TerminalGlyphInstance>.stride).loadUnaligned(as: TerminalGlyphInstance.self)
            }
            guard next() == (before ? cursor.pointee : .init()) else { return false }
            for row in 0..<height {
                guard slot.rows[row].start == offset && slot.rows[row].count == sources[row].len else { return false }
                for x in 0..<sources[row].len where next() != glyphs[row * (columns + 2) + x] { return false }
            }
            guard next() == (after ? cursor.pointee : .init()), offset == slot.glyphCount else { return false }
            return memcmp(slot.backgrounds.contents(), colors.baseAddress!, colors.count * 4) == 0
        }
    }

    @Test func independentSlotsPackCursorOnlyChangesAndShiftFollowingRows() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let slots = try (0..<3).map { _ in try #require(TerminalCellUpload(device: device)) }
        let grid = Grid(columns: 20, height: 3)
        let cell = SIMD2<Float>(10, 20)
        for slot in slots {
            #expect(slot.update(grid.input(), cell: cell) == 62 * 32 + 60 * 4)
            #expect(grid.matches(slot))
        }
        var cursorBytes = 0
        for revision in 1...30 {
            grid.revision += 1
            grid.before = revision.isMultiple(of: 2)
            let slot = slots[revision % 3]
            cursorBytes += try #require(slot.update(grid.input(), cell: cell))
            #expect(grid.matches(slot))
        }
        #expect(cursorBytes == 896)
        grid.edit(1, length: 21, value: 3)
        for slot in slots {
            _ = try #require(slot.update(grid.input(), cell: cell))
            #expect(grid.matches(slot))
        }
        grid.edit(1, length: 21, value: 9)
        #expect(slots[0].update(grid.input(), cell: cell) == 21 * 32 + 20 * 4)
        grid.before = false
        grid.after = true
        grid.revision += 1
        #expect(slots[0].update(grid.input(), cell: cell) == 64)
        #expect(grid.matches(slots[0]))
        let epoch = slots[0].geometryEpoch
        #expect(slots[0].update(grid.input(), cell: .init(11, 20)) == 63 * 32)
        #expect(slots[0].geometryEpoch == epoch + 1)
    }

    @Test func backgroundRowsCoalesceAcrossThreeFreeSlots() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let slots = try (0..<3).map { _ in try #require(TerminalCellUpload(device: device)) }
        let grid = Grid(columns: 240, height: 80)
        for y in 0..<grid.height { grid.sources[y].len = 0 }
        let cell = SIMD2<Float>(10, 20)
        for slot in slots { _ = try #require(slot.update(grid.input(), cell: cell)) }
        var bytes = 0
        for revision in 2..<32 {
            grid.edit(revision % 80, length: 0, value: UInt8(revision))
            let slot = slots[revision % 3]
            bytes += try #require(slot.update(grid.input(), cell: cell))
            #expect(grid.matches(slot))
        }
        #expect(bytes == 83_520)
    }

    @Test func retryGrowthAndResizePublishOnlyCompletedData() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let slot = try #require(TerminalCellUpload(device: device))
        let grid = Grid(columns: 240, height: 80)
        let cell = SIMD2<Float>(10, 20)
        #expect(slot.update(.init(), cell: cell) == 0)
        #expect(slot.glyphCount == 0)
        _ = try #require(slot.update(grid.input(), cell: cell))
        grid.edit(1, length: 241, value: 99)
        var invalid = grid.input()
        invalid.glyph_count = .max
        #expect(slot.update(invalid, cell: cell) == nil)
        #expect(slot.update(grid.input(), cell: cell) == (240 * 80 + 3) * 32)
        #expect(grid.matches(slot))
        for _ in 0..<30 { #expect(slot.update(grid.input(), cell: cell) == 0) }
        let smaller = Grid(columns: 120, height: 80)
        smaller.generation = grid.generation + 1
        smaller.revision = grid.revision + 1
        var resized = smaller.input()
        resized.invalidate = true
        #expect(slot.update(resized, cell: cell) == (120 * 80 + 2) * 32 + 120 * 80 * 4)
        #expect(smaller.matches(slot))
    }
}
