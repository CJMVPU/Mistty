import Darwin

/// POD buffers owned by the pane's fallible cell storage. Terminal
/// glyphs, colors and row descriptors can be copied verbatim to Metal.
nonisolated struct CellBuffer<Element> {
    var data: UnsafeMutablePointer<Element>?
    var capacity = 0

    mutating func reserve(_ needed: Int, preserving count: Int = 0, memory: TerminalCellRows) -> Bool {
        guard needed > capacity else { return true }
        let (grown, overflow) = capacity.addingReportingOverflow(capacity / 2)
        let size = max(needed, overflow ? needed : grown)
        guard let replacement = memory.allocate(Element.self, count: size) else { return false }
        if count > 0 { replacement.initialize(from: data!, count: count) }
        release(memory)
        data = replacement
        capacity = size
        return true
    }

    mutating func release(_ memory: TerminalCellRows) {
        memory.release(data)
        self = .init()
    }
}

private nonisolated struct GlyphRow {
    var buffer = CellBuffer<TerminalGlyphInstance>()
    var count = 0

    mutating func append(_ additional: Int, memory: TerminalCellRows) -> UnsafeMutableRawPointer? {
        let (needed, overflow) = count.addingReportingOverflow(additional)
        guard !overflow, buffer.reserve(needed, preserving: count, memory: memory) else { return nil }
        let start = buffer.data! + count
        count += additional
        return UnsafeMutableRawPointer(start)
    }
}

private nonisolated struct CellPlanes {
    var count = 0
    var columns = 0
    var rows: UnsafeMutablePointer<GlyphRow>?
    var sources: UnsafeMutablePointer<CellRowSource>?
    var backgrounds: UnsafeMutablePointer<UInt32>?
    var versions: UnsafeMutablePointer<UInt64>?
    var cursor: UnsafeMutablePointer<TerminalGlyphInstance>?

    init() {}

    init?(rows count: Int, columns: Int, version: UInt64, memory: TerminalCellRows) {
        self.count = count
        self.columns = columns
        guard count != 0 else { return }
        rows = memory.allocate(GlyphRow.self, count: count)
        rows?.initialize(repeating: .init(), count: count)
        sources = memory.allocate(CellRowSource.self, count: count)
        versions = memory.allocate(UInt64.self, count: count)
        cursor = memory.allocate(TerminalGlyphInstance.self, count: 1)
        backgrounds = memory.allocate(UInt32.self, count: count * columns)
        guard let rows, let sources, let versions, cursor != nil, columns == 0 || backgrounds != nil else {
            release(memory)
            return nil
        }
        for y in 0..<count {
            guard rows[y].buffer.reserve(columns * 3, memory: memory) else {
                release(memory)
                return nil
            }
        }
        sources.initialize(repeating: .init(), count: count)
        versions.initialize(repeating: version, count: count)
        backgrounds?.initialize(repeating: 0, count: count * columns)
    }

    mutating func release(_ memory: TerminalCellRows) {
        if let rows {
            for y in 0..<count { rows[y].buffer.release(memory) }
            rows.deinitialize(count: count)
        }
        memory.release(rows)
        memory.release(sources)
        memory.release(versions)
        memory.release(backgrounds)
        memory.release(cursor)
        self = .init()
    }
}

/// A pane's committed frame and one reusable row under construction. All
/// pointers loaned to the GPU upload path live under the pane's draw mutex.
nonisolated final class TerminalCellRows {

    fileprivate func allocate<Element>(_ type: Element.Type, count: Int) -> UnsafeMutablePointer<Element>? {
        let (bytes, overflow) = count.multipliedReportingOverflow(by: MemoryLayout<Element>.stride)
        guard count > 0, !overflow else { return nil }
        guard let buffer = malloc(bytes) else { return nil }
        return buffer.bindMemory(to: type, capacity: count)
    }

    fileprivate func release<Element>(_ buffer: UnsafeMutablePointer<Element>?) {
        guard let buffer else { return }
        free(buffer)
    }

    var size: CellExtent { .init(cols: UInt16(grid.columns), rows: UInt16(grid.count)) }

    var paint = TerminalPaintScratch()
    private(set) var composer: TerminalRowComposer?
    private var features: [OpenTypeFeature] = []

    func configure(grid: UnsafeRawPointer, features next: [OpenTypeFeature]) {
        guard composer == nil || features != next else { return }
        let service = grid.assumingMemoryBound(to: RenderFontGrid.self).pointee.release_service!
        composer = TerminalRowComposer(service: Unmanaged<CoreTextReleaseQueue>.fromOpaque(service).takeUnretainedValue(), features: next)
        features = next
    }
    private var grid = CellPlanes()
    private var scratch = GlyphRow()
    private var scratchColors = CellBuffer<UInt32>()
    private var editing: Int?
    private var cursorStyle = RenderCursorStyle.hidden
    private var glyphCount = 0
    private var rowGeneration: UInt64 = 0
    private var changed = true
    private var backgroundRevision: UInt64 = 0

    func resize(rows: Int, columns: Int) -> Bool {
        precondition(editing == nil)
        guard UInt16(exactly: rows) != nil, UInt16(exactly: columns) != nil else { return false }
        let next = backgroundRevision &+ 1
        guard let replacement = CellPlanes(rows: rows, columns: columns, version: next, memory: self) else { return false }
        grid.release(self)
        grid = replacement
        backgroundRevision = next
        cursorStyle = RenderCursorStyle.hidden
        glyphCount = rows == 0 ? 0 : 2
        changed = true
        return true
    }

    deinit {
        paint.release(self)
        grid.release(self)
        scratch.buffer.release(self)
        scratchColors.release(self)
    }

    func begin(_ row: Int) -> Bool {
        precondition(editing == nil && row < grid.count)
        guard scratchColors.reserve(grid.columns, memory: self),
              scratch.buffer.reserve(grid.columns * 3, memory: self) else { return false }
        if grid.columns > 0 { scratchColors.data!.initialize(repeating: 0, count: grid.columns) }
        scratch.count = 0
        editing = row
        return true
    }

    func finish(_ row: Int, commit: Bool) {
        precondition(editing == row)
        editing = nil
        guard commit else { return }
        swap(&scratch, &grid.rows![row])
        if grid.columns > 0 { background(row)!.update(from: scratchColors.data!, count: grid.columns) }
        publish(row)
        markBackground(row)
    }

    func background(_ row: Int) -> UnsafeMutablePointer<UInt32>? {
        editing == row ? scratchColors.data : grid.backgrounds.map { $0 + row * grid.columns }
    }

    private func publish(_ row: Int) {
        let contents = grid.rows![row]
        let previous = grid.sources![row].len
        grid.sources![row] = .init(glyphs: contents.count == 0 ? nil : UnsafeRawPointer(contents.buffer.data!), len: contents.count)
        glyphCount += contents.count - previous
        changed = true
    }

    private func markBackground(_ row: Int) {
        backgroundRevision &+= 1
        grid.versions![row] = backgroundRevision
    }

    func clear(_ row: Int) {
        precondition(editing == nil)
        if grid.columns > 0 { background(row)!.initialize(repeating: 0, count: grid.columns) }
        grid.rows![row].count = 0
        publish(row)
        markBackground(row)
    }

    func append(_ count: Int, row: Int) -> UnsafeMutableRawPointer? {
        precondition(count > 0)
        if editing == row { return scratch.append(count, memory: self) }
        precondition(editing == nil)
        guard let destination = grid.rows![row].append(count, memory: self) else { return nil }
        publish(row)
        return destination
    }

    func emit(_ glyphs: UnsafeBufferPointer<RowGlyph>, row: Int) -> Bool {
        guard !glyphs.isEmpty else { return true }
        let local = editing == row
        precondition(local || editing == nil)
        // An absent or zero-size glyph can consume a request without emitting a vertex.
        let destination = local ? scratch.append(glyphs.count, memory: self) : grid.rows![row].append(glyphs.count, memory: self)
        guard let destination else { return false }
        let written = TerminalRowInstances.emit(glyphs, y: UInt16(row), into: destination)
        if local {
            scratch.count -= glyphs.count - written
        } else {
            grid.rows![row].count -= glyphs.count - written
            publish(row)
        }
        return true
    }

    func setCursor(_ glyph: UnsafeRawPointer?, style: UInt8) {
        guard let glyph, let destination = grid.cursor, style != RenderCursorStyle.hidden else {
            cursorStyle = RenderCursorStyle.hidden
            return
        }
        destination.pointee = glyph.load(as: TerminalGlyphInstance.self)
        cursorStyle = style
    }

    func cursor(_ style: UnsafeMutablePointer<UInt8>?) -> UnsafeRawPointer? {
        style?.pointee = cursorStyle
        return cursorStyle == RenderCursorStyle.hidden ? nil : grid.cursor.map(UnsafeRawPointer.init)
    }

    func invalidate() { changed = true }

    func snapshot(revision: UInt64, invalidate: Bool) -> CellRowFrame {
        if changed { rowGeneration &+= 1; changed = false }
        let glyph = cursor(nil)
        let before = cursorStyle == RenderCursorStyle.block
        return .init(rows: grid.sources, versions: grid.versions, backgrounds: grid.backgrounds,
                     cursor_before: before ? glyph : nil, cursor_after: before ? nil : glyph,
                     row_count: grid.count, columns: grid.columns, glyph_count: glyphCount,
                     revision: revision, row_generation: rowGeneration, background_revision: backgroundRevision, invalidate: invalidate)
    }
}
