import Foundation
import CoreText
import GhosttyKit

typealias ShapingUnit = ghostty_shaping_unit_s
typealias ShapedCell = ghostty_shaped_cell_s
public typealias ShapingRun = ghostty_shaping_run_s
public typealias ShapingResult = ghostty_shaping_result_s

public typealias RunColumn = ghostty_run_column_s
public typealias RunSpan = ghostty_run_span_s
typealias RunFonts = ghostty_run_fonts_s

typealias ShapingRowBuffers = ghostty_shaping_row_buffers_s

nonisolated extension FontRasterResources {
    func grid(faces: UnsafeMutableRawPointer, releases: UnsafeMutableRawPointer?, metrics: FontCellMetrics) -> ghostty_font_grid_s {
        .init(resource_id: id, release_service: releases, codepoints: matches, glyphs: Unmanaged.passUnretained(glyphs).toOpaque(),
              atlas_grayscale: Unmanaged.passUnretained(grayscale).toOpaque(), atlas_color: Unmanaged.passUnretained(color).toOpaque(),
              faces: faces, lock: lock, metrics: metrics)
    }
}

/// Shared font grids are scoped to one App. Keys have content equality, including hash collisions.
nonisolated final class FontGridRegistry: @unchecked Sendable {
    struct Key: Hashable {
        let settings: FontGridPlan.Settings
        let points: Float
        let xdpi, ydpi: UInt16
    }

    private final class Entry {
        let key: Key
        let faces: ConfiguredFontFaces
        let resources: FontRasterResources
        let grid: UnsafeMutablePointer<ghostty_font_grid_s>
        var references = 1

        init?(key: Key, source: FontGridPlan, size: ghostty_pane_font_s, releases: CoreTextReleaseQueue,
              allocate: (Int) -> UnsafeMutableRawPointer?) {
            self.key = key
            faces = ConfiguredFontFaces(source, size: size, diagnostics: true)
            guard (try? faces.populate()) != nil, let resources = FontRasterResources(),
                  let memory = allocate(MemoryLayout<ghostty_font_grid_s>.stride) else { return nil }
            self.resources = resources
            grid = memory.bindMemory(to: ghostty_font_grid_s.self, capacity: 1)
            grid.initialize(to: resources.grid(faces: Unmanaged.passUnretained(faces).toOpaque(),
                                               releases: Unmanaged.passUnretained(releases).toOpaque(), metrics: faces.metrics))
        }

        var lease: ghostty_font_grid_ref_s {
            let metrics = grid.pointee.metrics
            return .init(key: Unmanaged.passUnretained(self).toOpaque(), grid: grid,
                         cell: .init(width: metrics.cell_width, height: metrics.cell_height))
        }

        deinit { grid.deinitialize(count: 1); free(grid) }
    }

    private var entries: [Key: Entry] = [:]
    private let lock = NSLock()
    private let releases = CoreTextReleaseQueue()

    private let allocate: (Int) -> UnsafeMutableRawPointer?

    init(allocateGrid: @escaping (Int) -> UnsafeMutableRawPointer? = malloc) { allocate = allocateGrid }

    func acquire(_ source: FontGridPlan, size: ghostty_pane_font_s) -> ghostty_font_grid_ref_s? {
        let key = Key(settings: source.settings, points: size.points, xdpi: size.xdpi, ydpi: size.ydpi)
        lock.lock()
        defer { lock.unlock() }
        if let entry = entries[key] {
            entry.references += 1
            return entry.lease
        }
        guard let entry = Entry(key: key, source: source, size: size, releases: releases, allocate: allocate) else { return nil }
        entries[key] = entry
        return entry.lease
    }

    func release(_ handle: UnsafeRawPointer) {
        lock.lock()
        defer { lock.unlock() }
        let entry = Unmanaged<Entry>.fromOpaque(handle).takeUnretainedValue()
        precondition(entries[entry.key] === entry && entry.references > 0)
        entry.references -= 1
        if entry.references == 0 { entries.removeValue(forKey: entry.key) }
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    deinit {
        entries.removeAll()
        releases.close()
    }
}
