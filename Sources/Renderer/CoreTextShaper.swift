import CoreText

nonisolated enum CoreTextShaper {
    // The terminal already establishes cell order. Force even embedding level
    // so Core Text cannot reorder a trailing space into a separate leading run.
    // Core Text queries this immutable CF dictionary on every run.
    private nonisolated(unsafe) static let options: CFDictionary? = {
        var level: Int32 = 0
        guard let number = CFNumberCreate(nil, .sInt32Type, &level) else { return nil }
        var key: UnsafeRawPointer? = UnsafeRawPointer(Unmanaged.passUnretained(kCTTypesetterOptionForcedEmbeddingLevel).toOpaque())
        var value: UnsafeRawPointer? = UnsafeRawPointer(Unmanaged.passUnretained(number).toOpaque())
        var keys = kCFTypeDictionaryKeyCallBacks
        var values = kCFTypeDictionaryValueCallBacks
        return withExtendedLifetime(number) { CFDictionaryCreate(nil, &key, &value, 1, &keys, &values) }
    }()

    static func shape(
        text: UnsafeBufferPointer<UInt16>, units: UnsafePointer<ShapingUnit>, attributes: CFDictionary,
        releases: CoreTextReleaseClient, storage: (Int) -> UnsafeMutablePointer<ShapedCell>?
    ) -> Int {
        // The run iterator reuses its UTF-16 buffer immediately after shaping.
        // The layout objects keep their own text until the release worker drains them.
        guard let options,
              let string = CFStringCreateWithCharacters(nil, text.baseAddress, text.count),
              let attributed = CFAttributedStringCreate(nil, string, attributes),
              let setter = CTTypesetterCreateWithAttributedStringAndOptions(attributed, options) else { return -1 }
        let line = CTTypesetterCreateLine(setter, CFRange(location: 0, length: 0))
        let count = CTLineGetGlyphCount(line)
        if count > 0 {
            guard let output = storage(count) else { return -1 }
            var grid = Grid(units: units, cells: .init(start: output, count: count))
            let runs = CTLineGetGlyphRuns(line)
            for index in 0..<CFArrayGetCount(runs) {
                let run = Unmanaged<CTRun>.fromOpaque(CFArrayGetValueAtIndex(runs, index)).takeUnretainedValue()
                grid.append(run)
            }
            // Swift's stable sort preserves mark order within a terminal cell.
            if grid.nonMonotonic { grid.cells.sort { $0.x < $1.x } }
        }
        releases.append(string, attributed, setter, line)
        return count
    }

    private struct Grid {
        let units: UnsafePointer<ShapingUnit>
        var cells: UnsafeMutableBufferPointer<ShapedCell>
        var written = 0
        var nonMonotonic = false
        var advance = 0.0
        var furthestCluster: UInt32 = 0
        var cellStart = 0.0
        var cellCluster: UInt32 = 0

        mutating func append(_ run: CTRun) {
            let status = CTRunGetStatus(run)
            if status.contains(.rightToLeft) || status.contains(.nonMonotonic) { nonMonotonic = true }
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { return }
            let all = CFRange(location: 0, length: 0)
            let nativePositions = CTRunGetPositionsPtr(run)
            let nativeAdvances = CTRunGetAdvancesPtr(run)
            let nativeIndices = CTRunGetStringIndicesPtr(run)
            let nativeGlyphs = CTRunGetGlyphsPtr(run)
            if let positions = nativePositions, let advances = nativeAdvances,
               let indices = nativeIndices, let glyphs = nativeGlyphs {
                for i in 0..<count {
                    append(glyphs[i], at: indices[i], position: positions[i], width: advances[i].width)
                }
                return
            }
            let stride = (nativePositions == nil ? MemoryLayout<CGPoint>.stride : 0)
                + (nativeAdvances == nil ? MemoryLayout<CGSize>.stride : 0)
                + (nativeIndices == nil ? MemoryLayout<CFIndex>.stride : 0)
                + (nativeGlyphs == nil ? MemoryLayout<CGGlyph>.stride : 0)
            withUnsafeTemporaryAllocation(byteCount: stride * count, alignment: MemoryLayout<CGPoint>.alignment) { memory in
                var offset = 0
                func values<T>(_ direct: UnsafePointer<T>?, _ copy: (UnsafeMutablePointer<T>) -> Void) -> UnsafePointer<T> {
                    if let direct { return direct }
                    guard let base = memory.baseAddress else { preconditionFailure("Missing Core Text run storage") }
                    let output = base.advanced(by: offset).bindMemory(to: T.self, capacity: count)
                    offset += MemoryLayout<T>.stride * count
                    copy(output)
                    return UnsafePointer(output)
                }

                // Store absent arrays in descending alignment. The common path
                // uses the borrowed pointers above without a scratch allocation.
                let positions = values(nativePositions) { CTRunGetPositions(run, all, $0) }
                let advances = values(nativeAdvances) { CTRunGetAdvances(run, all, $0) }
                let indices = values(nativeIndices) { CTRunGetStringIndices(run, all, $0) }
                let glyphs = values(nativeGlyphs) { CTRunGetGlyphs(run, all, $0) }
                for i in 0..<count {
                    append(glyphs[i], at: indices[i], position: positions[i], width: advances[i].width)
                }
            }
        }

        mutating func append(_ glyph: CGGlyph, at index: Int, position: CGPoint, width: Double) {
            let cluster = units[index].cluster
            if cluster != cellCluster && cluster > furthestCluster {
                // An out-of-order vowel or mark can refer back to a ligature.
                // Only the first codepoint of a new cluster may reset its origin.
                var previous = index - 1
                while previous >= 0 && units[previous].codepoint == 0 { previous -= 1 }
                if previous < 0 || units[previous].cluster != cluster {
                    cellStart = advance
                    cellCluster = cluster
                }
            }
            cells[written] = .init(x: UInt16(cellCluster), x_offset: Int16((position.x - cellStart).rounded()),
                                   y_offset: Int16(position.y.rounded()), glyph_index: UInt32(glyph))
            written += 1
            advance += width
            furthestCluster = max(furthestCluster, cluster)
        }
    }

}
