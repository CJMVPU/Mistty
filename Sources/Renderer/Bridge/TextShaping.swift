import Foundation
import CoreText
import Synchronization

nonisolated struct ShapingRun {
    var hash: UInt64 = 0
    var attributes: CFDictionary?
    var units: UnsafePointer<ShapingUnit>!
    var count = 0
}

nonisolated struct RenderSceneSettings {
    var grid: RenderFontGrid?
    var geometry = PaneGeometry()
    var visible = false
    var focused = false
}

/// The resources own the lock and match table for the lifetime of the grid.
/// Readers and writers synchronize mutable glyph state with this shared lock.
nonisolated final class RenderFontGrid: @unchecked Sendable {
    let resources: FontRasterResources
    let faces: ConfiguredFontFaces
    let releases: CoreTextReleaseQueue
    let metrics: FontCellMetrics

    init(resources: FontRasterResources, faces: ConfiguredFontFaces, releases: CoreTextReleaseQueue) {
        self.resources = resources
        self.faces = faces
        self.releases = releases
        metrics = faces.metrics
    }

    var cell: SessionCellSize { .init(width: metrics.cell_width, height: metrics.cell_height) }
    var lock: ReadWriteLock { resources.lock }
}

/// The registry shares live grids without extending the lifetime of a closed pane.
nonisolated final class FontGridRegistry: @unchecked Sendable {
    private struct Key: Hashable {
        let settings: FontGridPlan.Settings
        let points: Float
        let xdpi, ydpi: UInt16
    }

    private struct Entry: Sendable {
        weak var grid: RenderFontGrid?
    }

    private let entries = Mutex<[Key: Entry]>([:])
    private let releases = CoreTextReleaseQueue()
    private let makeResources: () -> FontRasterResources?

    init(makeResources: @escaping () -> FontRasterResources? = { FontRasterResources() }) {
        self.makeResources = makeResources
    }

    func acquire(_ source: FontGridPlan, size: RasterFontSize) -> RenderFontGrid? {
        let key = Key(settings: source.settings, points: size.points, xdpi: size.xdpi, ydpi: size.ydpi)
        return entries.withLock { entries in
            if let grid = entries[key]?.grid { return grid }
            entries = entries.filter { $0.value.grid != nil }
            let faces = ConfiguredFontFaces(source, size: size, diagnostics: true)
            guard (try? faces.populate()) != nil, let resources = makeResources() else { return nil }
            let grid = RenderFontGrid(resources: resources, faces: faces, releases: releases)
            entries[key] = Entry(grid: grid)
            return grid
        }
    }

    var count: Int { entries.withLock { $0.values.count { $0.grid != nil } } }

    deinit { releases.close() }
}
