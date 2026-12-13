import Metal
import simd

nonisolated struct TerminalGlyphGeometry {
    typealias Point = SIMD2<Float>

    struct Bounds: Equatable {
        var min, max: Point
    }

    struct Row {
        let version: UInt64
        let start, count: Int
        // Borrowed during update. The cache stores only numeric geometry.
        let glyphs: UnsafeRawPointer?
    }

    struct Cursor {
        let row: Int
        let screen, padding: Point
        let bounds: Bounds
        let minShift, maxShift: Float
    }

    private struct CachedRow {
        var version: UInt64
        var start, count: Int
        var bounds: Bounds?
    }

    private var rows: [CachedRow] = []
    private var revision: UInt64?
    private var epoch: UInt64?
    private var cellSize = Point.zero

    /// Only a changed row's CPU glyphs are scanned. Moving a packed row changes
    /// its range but preserves its bounds, including combining marks and overhangs.
    mutating func update<Rows: RandomAccessCollection>(_ input: Rows, cellSize: Point, revision: UInt64, epoch: UInt64)
    where Rows.Index == Int, Rows.Element == Row {
        let full = self.epoch != epoch || self.cellSize != cellSize || rows.count != input.count
        guard full || self.revision != revision else { return }
        if full {
            rows.removeAll(keepingCapacity: true)
            rows.reserveCapacity(input.count)
        }
        for index in input.indices {
            let row = input[index]
            if full {
                rows.append(.init(version: row.version, start: row.start, count: row.count, bounds: Self.bounds(row, cellSize)))
            } else {
                if rows[index].version != row.version || rows[index].count != row.count {
                    rows[index].bounds = Self.bounds(row, cellSize)
                    rows[index].version = row.version
                }
                rows[index].start = row.start
                rows[index].count = row.count
            }
        }
        self.revision = revision
        self.epoch = epoch
        self.cellSize = cellSize
    }

    private static func bounds(_ row: Row, _ cellSize: Point) -> Bounds? {
        guard let base = row.glyphs else { return nil }
        var result: Bounds?
        for index in 0..<row.count {
            let cell = base.loadUnaligned(fromByteOffset: index * MemoryLayout<TerminalGlyphInstance>.stride, as: TerminalGlyphInstance.self)
            guard cell.size.x != 0, cell.size.y != 0 else { continue }
            let lo = Point(Float(cell.grid.x) * cellSize.x + Float(cell.bearings.x),
                           (Float(cell.grid.y) + 1) * cellSize.y - Float(cell.bearings.y))
            let hi = lo + Point(cell.size)
            if let old = result {
                result = .init(min: simd_min(old.min, lo), max: simd_max(old.max, hi))
            } else {
                result = .init(min: lo, max: hi)
            }
        }
        return result
    }

    func overlay(glyphCount: Int, layer: TerminalFramePlan.Cursor, cursor: Cursor) -> TerminalFramePlan.Overlay {
        guard glyphCount > 0 else { return .empty }
        if layer == .none {
            guard rows.indices.contains(cursor.row) else { return .init(start: 0, count: 0, cursorSlots: true, scissor: nil) }
            let row = rows[cursor.row]
            return .init(start: row.start, count: row.count, cursorSlots: true, scissor: nil)
        }
        // Animated bars and underlines leave the glyph color unchanged.
        guard layer == .belowText, let scissor = Self.clip(cursor.bounds, to: cursor.screen) else { return .empty }
        var first: Int?
        var end = 0
        for row in rows {
            guard let bounds = row.bounds else { continue }
            let lo = bounds.min + cursor.padding + Point(0, cursor.minShift)
            let hi = bounds.max + cursor.padding + Point(0, cursor.maxShift)
            // Include a pixel of conservatism at raster edges.
            if lo.x > cursor.bounds.max.x + 1 || hi.x < cursor.bounds.min.x - 1 ||
                lo.y > cursor.bounds.max.y + 1 || hi.y < cursor.bounds.min.y - 1 { continue }
            if first == nil { first = row.start }
            end = row.start + row.count
        }
        guard let first else { return .empty }
        return .init(start: first, count: end - first, cursorSlots: false, scissor: scissor)
    }

    static func clip(_ bounds: Bounds, to screen: Point) -> MTLScissorRect? {
        guard bounds.min.x.isFinite, bounds.min.y.isFinite, bounds.max.x.isFinite, bounds.max.y.isFinite,
              screen.x.isFinite, screen.y.isFinite, screen.x > 0, screen.y > 0 else { return nil }
        let lo = simd_clamp(bounds.min, .zero, screen).rounded(.down)
        let hi = simd_clamp(bounds.max, .zero, screen).rounded(.up)
        guard hi.x > lo.x, hi.y > lo.y else { return nil }
        return .init(x: Int(lo.x), y: Int(lo.y), width: Int(hi.x) - Int(lo.x), height: Int(hi.y) - Int(lo.y))
    }
}
