import CoreText
import Darwin

/// A frame borrows one shared grid. The reader never upgrades a live lock,
/// and a writer always rechecks the cache after another pane could have drawn.
nonisolated final class TerminalFontRaster: RowFontSource {
    private let grid: UnsafePointer<RenderFontGrid>
    private let lock: UnsafeMutablePointer<pthread_rwlock_t>
    private let faces: ConfiguredFontFaces
    private let glyphs: TerminalGlyphCache
    let trace: TerminalFrameTrace?
    let batch: CellBatch
    var id: UInt64 { grid.pointee.resource_id }
    static let sprite = UInt16(ConfiguredFontFaces.sprite)
    private var calls: UInt64 = 0
    private var misses: UInt64 = 0
    private var wait: UInt64 = 0
    private var raster: UInt64 = 0
    var shapes: UInt64 = 0
    var uncached: UInt64 = 0
    var shaping: UInt64 = 0
    var now: UInt64 { trace == nil ? 0 : clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    init(_ batch: CellBatch) {
        self.batch = batch
        grid = batch.grid
        let record = batch.grid.pointee
        lock = record.lock.assumingMemoryBound(to: pthread_rwlock_t.self)
        faces = Unmanaged<ConfiguredFontFaces>.fromOpaque(record.faces).takeUnretainedValue()
        glyphs = .borrow(record.glyphs)
        trace = batch.trace.map { Unmanaged<TerminalFrameTrace>.fromOpaque($0).takeUnretainedValue() }
    }

    func record() {
        guard let trace else { return }
        if calls > 0 {
            trace.emit("glyph_lock", wait, calls, misses)
            trace.emit("glyph_raster", raster, misses, 0)
        }
        if shapes > 0 { trace.emit("shape", shapes, uncached, shaping) }
    }

    private func unlock() { precondition(pthread_rwlock_unlock(lock) == 0) }
    private func read() { precondition(pthread_rwlock_rdlock(lock) == 0) }

    func plan(_ row: CoreTextRunPlanner.Row) -> Int {
        read()
        defer { unlock() }
        return row.plan(fonts: self)
    }

    func coversGlyph(_ index: UInt16, _ scalar: UInt32, _ mode: UInt8) -> Bool {
        faces.supports(index, scalar: scalar, mode: mode)
    }

    func matchFace(_ request: FontMatch) -> Int32 {
        let found = grid.pointee.codepoints.pointee.lookup(request)
        guard found == -2 else { return found }
        unlock()
        defer { read() }
        let result = FontMatchTable.resolve(grid.pointee.codepoints, lock: lock, request: request,
                                            missed: true) { faces.loadedIndex(request) }
        return result < -1 ? -2 : result
    }

    func font(_ index: UInt16) -> CTFont? {
        read()
        defer { unlock() }
        return faces.loadedFace(index)?.font
    }

    private func beginGlyphs() {
        let start = now
        read()
        if trace != nil { wait += now - start }
    }

    func resolve(_ work: RowWorkView) {
        guard work.glyph_count > 0 else { return }
        beginGlyphs()
        defer { unlock() }
        var lookup = RowGlyphLookup()
        lookup.sprite_face = Self.sprite
        lookup.thicken = batch.thicken
        lookup.strength = batch.strength
        let hits = lookup.resolve(.init(start: work.glyphs, count: work.glyph_count), cells: work.cells, glyphs: glyphs) { key, column, decoration in
            let cell = work.cells[Int(column)]
            return self.load(key, scalar: decoration ? 0 : cell.codepoint, placement: decoration ? 0 : (cell.symbol ? 2 : 1)) != nil
        }
        if trace != nil { calls += UInt64(hits) }
    }

    /// Called with a shared lock. Cache entries and atlas coordinates are
    /// published together, only after successful rasterization.
    private func load(_ key: RenderGlyphKey, scalar: UInt32, placement: UInt8) -> CachedGlyph? {
        unlock()
        let start = now
        precondition(pthread_rwlock_wrlock(lock) == 0)
        defer { unlock(); beginGlyphs() }
        if trace != nil { wait += now - start; calls += 1 }
        if let hit = glyphs.find(key) { return hit.pointee }
        guard glyphs.reserve() else { return nil }
        let draw = now
        defer { if trace != nil { misses += 1; raster += now - draw } }
        let face = key.face == Self.sprite ? nil : faces.loadedFace(key.face)
        guard face != nil || key.face == Self.sprite else { return nil }
        let color = face?.colors?.contains(UInt16(key.glyph)) == true
        let handle = (color ? grid.pointee.atlas_color : grid.pointee.atlas_grayscale)!
        var result = CachedGlyph()
        func drawOnce() -> UInt8 {
            var packed = AtlasGlyph()
            var metrics = grid.pointee.metrics
            let status: UInt8
            if let face {
                let code = rasterizeCoreTextGlyph(Unmanaged.passUnretained(face).toOpaque(), UInt16(key.glyph), key.thicken,
                                                  key.strength, handle, &metrics, scalar, color ? 3 : placement, key.constraint, &packed)
                status = code == 3 ? 1 : (code == 0 ? 0 : 2)
            } else {
                let width = metrics.cell_width * UInt32(max(1, key.cell_width))
                let code = rasterizeGridSprite(handle, key.glyph, &metrics, width, &packed)
                status = code == 5 ? vectorMask(key.glyph, width: width, atlas: .borrow(handle), output: &packed) : code
            }
            result = .init(width: packed.region.width, height: packed.region.height, offset_x: packed.offset_x,
                           offset_y: packed.offset_y, atlas_x: packed.region.x, atlas_y: packed.region.y, color: color)
            return status
        }
        var status = drawOnce()
        if status == 1 {
            let atlas = TerminalGlyphAtlas.borrow(handle)
            let grow = now
            let (size, overflow) = atlas.size.multipliedReportingOverflow(by: 2)
            guard !overflow, atlas.grow(size: size) else { return nil }
            trace?.emit("atlas_grow", now - grow, UInt64(size), color ? 1 : 0)
            status = drawOnce()
        }
        guard status == 0 else { return nil }
        glyphs.publish(key, result)
        return result
    }

    /// Only the remaining path rasterizer borrows pixels. The atlas, skyline
    /// and cache never leave the grid, including when the first insertion fills it.
    private func vectorMask(_ scalar: UInt32, width: UInt32, atlas: TerminalGlyphAtlas, output: inout AtlasGlyph) -> UInt8 {
        var metrics = grid.pointee.metrics
        let height = Int(metrics.cell_height)
        let stride = Int(width) + 2 * Int(width / 4)
        let count = stride * (height + 2 * (height / 4))
        guard let pixels = malloc(count) else { return 2 }
        defer { free(pixels) }
        guard rasterizeVectorMask(&metrics, scalar, width, pixels.assumingMemoryBound(to: UInt8.self), count, &output) else { return 2 }
        let region = output.region
        let offset = Int(region.y) * stride + Int(region.x)
        let source = region.width == 0 || region.height == 0 ? nil : UnsafeRawPointer(pixels + offset)
        output.region.x = 0
        output.region.y = 0
        return atlas.insert(&output.region, source: source, stride: stride).rawValue
    }

    private func glyph(_ key: RenderGlyphKey) -> CachedGlyph? {
        beginGlyphs()
        defer { unlock() }
        if let hit = glyphs.find(key) {
            if trace != nil { calls += 1 }
            return hit.pointee
        }
        return load(key, scalar: 0, placement: 0)
    }

    func decoration(_ kind: TerminalDecoration, width: UInt8) -> CachedGlyph? {
        glyph(.init(glyph: kind.rawValue, face: Self.sprite, cell_width: width, strength: 255, constraint: 1, thicken: false))
    }

    func character(_ scalar: UInt32, width: UInt8, preedit: Bool) -> CachedGlyph? {
        read()
        let index = matchFace(.init(scalar: scalar, style: 0, presentation: 1))
        unlock()
        guard index >= 0, let font = font(UInt16(index)) else { return nil }
        var pair = InlineArray<2, UniChar>(repeating: 0)
        var ids = InlineArray<2, CGGlyph>(repeating: 0)
        var characters = pair.mutableSpan
        var glyphIDs = ids.mutableSpan
        let found = characters.withUnsafeMutableBufferPointer { chars in
            let count = CFStringGetSurrogatePairForLongCharacter(scalar, chars.baseAddress!) ? 2 : 1
            return glyphIDs.withUnsafeMutableBufferPointer {
                CTFontGetGlyphsForCharacters(font, chars.baseAddress!, $0.baseAddress!, count)
            }
        }
        guard found else { return nil }
        return glyph(.init(glyph: UInt32(ids[0]), face: UInt16(index), cell_width: width,
                           strength: preedit ? batch.strength : 255, constraint: 1, thicken: preedit && batch.thicken))
    }
}
