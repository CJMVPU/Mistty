import Metal

/// Packed cell buffers for a single in-flight frame. Only the renderer that has
/// reserved this slot may update them. A replacement is published after allocation succeeds.
nonisolated final class TerminalCellUpload {
    struct Row {
        var version: UInt64 = 0
        var start = 0
        var count = 0
    }

    private let device: any MTLDevice
    private var glyphStorage, backgroundStorage: TerminalGPUResources.MappedBuffer
    var glyphs: any MTLBuffer { glyphStorage.buffer }
    var backgrounds: any MTLBuffer { backgroundStorage.buffer }
    private(set) var rows: [Row] = []
    private(set) var glyphCount = 0
    private(set) var geometry = TerminalGlyphGeometry()
    private(set) var geometryEpoch: UInt64 = 0
    private var glyphRevision, backgroundRevision, rowGeneration: UInt64?
    private var cellSize = SIMD2<Float>.zero
    private var backgroundVersions: [UInt64] = []
    private var columns = 0
    private var firstCursor = TerminalGlyphInstance(), lastCursor = TerminalGlyphInstance()
    private static let glyphStride = MemoryLayout<TerminalGlyphInstance>.stride

    init?(device: any MTLDevice) {
        guard let glyphs = TerminalGPUResources.MappedBuffer(device: device, bytes: Self.glyphStride),
              let backgrounds = TerminalGPUResources.MappedBuffer(device: device, bytes: 4) else { return nil }
        self.device = device
        glyphStorage = glyphs
        backgroundStorage = backgrounds
    }

    /// Source pointers are borrowed. The slot retains only its own buffers and row metadata.
    func update(_ input: CellUploadInput, cell: SIMD2<Float>) -> Int? {
        guard let bg = updateBackgrounds(input), let fg = updateGlyphs(input, cell: cell) else { return nil }
        return bg + fg
    }

    private func updateGeometry(from input: CellUploadInput) {
        let prepared = rows.indices.lazy.map { [rows] index in
            let row = rows[index]
            return TerminalGlyphGeometry.Row(version: row.version, start: row.start, count: row.count, glyphs: input.rows[index].glyphs)
        }
        geometry.update(prepared, cellSize: cellSize, revision: input.row_generation, epoch: geometryEpoch)
    }

    private func updateBackgrounds(_ input: CellUploadInput) -> Int? {
        if backgroundRevision == input.background_revision && columns == input.columns && backgroundVersions.count == input.row_count { return 0 }
        let previouslyValid = backgroundRevision != nil
        backgroundRevision = nil
        let length = input.columns * input.row_count * 4
        let grow = backgroundStorage.capacity < length
        let full = columns != input.columns || backgroundVersions.count != input.row_count || grow || !previouslyValid
        // A failed growth forces a fresh copy even if the next frame uses an older layout.
        if grow {
            guard let next = TerminalGPUResources.MappedBuffer(device: device, bytes: length, growing: true) else { return nil }
            backgroundStorage = next
        }
        let dst = backgroundStorage.address
        let versions = UnsafeBufferPointer(start: input.versions, count: input.row_count)
        var copied = 0
        if full {
            if length > 0 { dst.copyMemory(from: input.backgrounds, byteCount: length) }
            copied = length
            if backgroundVersions.count != versions.count {
                backgroundVersions = Array(versions)
            } else {
                backgroundVersions.withUnsafeMutableBufferPointer { _ = $0.update(from: versions) }
            }
        } else {
            let stride = input.columns * 4
            backgroundVersions.withUnsafeMutableBufferPointer { cache in
                var row = 0
                while row < versions.count {
                    if cache[row] == versions[row] { row += 1; continue }
                    let start = row
                    repeat {
                        cache[row] = versions[row]
                        row += 1
                    } while row < versions.count && cache[row] != versions[row]
                    let bytes = (row - start) * stride
                    if bytes > 0 { (dst + start * stride).copyMemory(from: input.backgrounds + start * stride, byteCount: bytes) }
                    copied += bytes
                }
            }
        }
        columns = input.columns
        backgroundRevision = input.background_revision
        return copied
    }

    private func updateGlyphs(_ input: CellUploadInput, cell: SIMD2<Float>) -> Int? {
        if !input.invalidate && glyphRevision == input.revision && cell == cellSize { return 0 }
        let old = glyphRevision
        glyphRevision = nil
        guard input.row_count > 0 else {
            if !rows.isEmpty {
                rows.removeAll(keepingCapacity: true)
                updateGeometry(from: input)
            }
            glyphCount = 0
            return 0
        }
        let stride = Self.glyphStride
        let (bytes, overflow) = input.glyph_count.multipliedReportingOverflow(by: stride)
        guard !overflow else { return nil }
        let grow = bytes > glyphStorage.capacity
        let full = input.invalidate || old == nil || cell != cellSize || rows.count != input.row_count || grow
        if grow {
            guard let next = TerminalGPUResources.MappedBuffer(device: device, bytes: bytes, growing: true) else { return nil }
            glyphStorage = next
        }
        if rows.count != input.row_count { rows = Array(repeating: .init(), count: input.row_count) }
        let dst = glyphStorage.address
        var offset = 1, copied = 0
        let updateRows = full || rowGeneration != input.row_generation
        if updateRows {
            rows.withUnsafeMutableBufferPointer { cache in
                for index in cache.indices {
                    let source = input.rows[index]
                    let version = input.versions[index]
                    let previous = cache[index]
                    if full || previous.version != version || previous.start != offset || previous.count != source.len {
                        if source.len > 0 {
                            (dst + offset * stride).copyMemory(from: source.glyphs, byteCount: source.len * stride)
                            copied += source.len
                        }
                        cache[index] = .init(version: version, start: offset, count: source.len)
                    }
                    offset += source.len
                }
            }
        } else { offset = input.glyph_count - 1 }
        rowGeneration = input.row_generation
        let first = input.cursor_before?.loadUnaligned(as: TerminalGlyphInstance.self) ?? .init()
        let last = input.cursor_after?.loadUnaligned(as: TerminalGlyphInstance.self) ?? .init()
        if full || first != firstCursor {
            dst.storeBytes(of: first, as: TerminalGlyphInstance.self)
            copied += 1
        }
        if full || last != lastCursor || glyphCount != input.glyph_count {
            (dst + offset * stride).storeBytes(of: last, as: TerminalGlyphInstance.self)
            copied += 1
        }
        firstCursor = first
        lastCursor = last
        glyphCount = input.glyph_count
        glyphRevision = input.revision
        cellSize = cell
        if full { geometryEpoch &+= 1 }
        if updateRows { updateGeometry(from: input) }
        return copied * stride
    }
}
