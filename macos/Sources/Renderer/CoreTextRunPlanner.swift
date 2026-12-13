import Darwin

/// Each run uses one face and is position independent. Every
/// scalar, including combining marks, records the column relative to its run.
nonisolated enum CoreTextRunPlanner {
    struct Row {
        let columns: UnsafeMutableBufferPointer<RunColumn>
        let selectionStart, selectionEnd, cursor: Int
        let spans: UnsafeMutablePointer<RunSpan>
        let scalars: UnsafeMutablePointer<ShapingUnit>

        private func startsRun(_ column: RunColumn, at index: Int, after start: Int) -> Bool {
            if index == start { return false }
            let previous = columns[index - 1]
            if previous.plain && column.plain {
                switch (previous.scalar, column.scalar) {
                case (102, 108), (102, 105), (115, 116): return true // fl, fi, st
                default: break
                }
            }
            if previous.style_id != column.style_id {
                let first = columns[start]
                if first.style_flags != column.style_flags || first.foreground != column.foreground
                    || first.underline != column.underline { return true }
            }
            return column.mark_count == 0 && ((start == cursor && index == start + 1) || (start < cursor && index == cursor))
        }

        func plan(fonts: some RowFontSource) -> Int {
            // Resolve natural styles in screen order before breaking runs. This
            // also fixes the order in which new fallback faces enter the grid.
            for x in columns.indices where !columns[x].spacer && columns[x].style_flags & 32 == 0 {
                guard let glyph = fonts.resolve(columns[x], style: UInt8(columns[x].style_flags & 3)) else { return -1 }
                columns[x].face = glyph.face
                columns[x].replacement = glyph.replacement
            }
            var index = 0, runCount = 0, scalarCount = 0
            while index < columns.count {
                let first = columns[index]
                if first.style_flags & 32 != 0 { index += 1; continue } // SGR invisible
                let start = index, firstScalar = scalarCount, fontStyle = UInt8(first.style_flags & 3)
                var face: UInt16 = 0
                while index < columns.count {
                    let column = columns[index]
                    if index > start && ((selectionStart > 0 && index == selectionStart)
                        || (selectionEnd > 0 && index == selectionEnd + 1)) { break }
                    if column.spacer { index += 1; continue }
                    if startsRun(column, at: index, after: start) { break }

                    var cellFace = column.face, replacement = column.replacement
                    // A run can start on a spacer. If the following cell shares
                    // its predecessor's style ID, preserve the run's initial face style.
                    if column.style_flags & 3 != UInt16(fontStyle) || column.style_flags & 32 != 0 {
                        guard let glyph = fonts.resolve(column, style: fontStyle) else { return -1 }
                        cellFace = glyph.face
                        replacement = glyph.replacement
                    }
                    if index == start { face = cellFace }
                    if cellFace != face { break }
                    let cluster = UInt32(index - start)
                    let blank = column.scalar == 0 || column.scalar == 0x10eeee
                    scalars[scalarCount] = .init(codepoint: replacement != 0 ? replacement : (blank ? 32 : column.scalar), cluster: cluster)
                    scalarCount += 1
                    if replacement == 0 && column.scalar != 0x10eeee {
                        for stored in UnsafeBufferPointer(start: column.marks, count: column.mark_count) {
                            let mark = stored & 0x1f_ffff // The low 21 bits hold the scalar.
                            if mark == 0xfe0e || mark == 0xfe0f { continue }
                            scalars[scalarCount] = .init(codepoint: mark, cluster: cluster)
                            scalarCount += 1
                        }
                    }
                    index += 1
                }
                spans[runCount] = .init(first_scalar: firstScalar, scalar_count: scalarCount - firstScalar,
                                        offset: UInt16(start), columns: UInt16(index - start), face: face)
                runCount += 1
            }
            return runCount
        }
    }

    /// Core Text returns UTF-16 string indices. The low surrogate belongs to
    /// the same terminal cluster and has no independent codepoint.
    static func encode(_ scalars: UnsafeBufferPointer<ShapingUnit>, text: UnsafeMutablePointer<UInt16>,
                       units: UnsafeMutablePointer<ShapingUnit>) -> Int {
        var index = 0
        for scalar in scalars {
            units[index] = scalar
            if scalar.codepoint <= 0xffff {
                text[index] = UInt16(scalar.codepoint)
            } else {
                let value = scalar.codepoint - 0x10000
                text[index] = UInt16(0xd800 + (value >> 10))
                index += 1
                text[index] = UInt16(0xdc00 + (value & 0x3ff))
                units[index] = .init(codepoint: 0, cluster: scalar.cluster)
            }
            index += 1
        }
        return index
    }
}

/// A shaping session reuses these buffers for successive rows. A displaced iterator rebuilds its row before reading it again.
nonisolated final class CoreTextRunBuffers {
    private let allocate: (Int) -> UnsafeMutableRawPointer?
    private var rows: UnsafeMutableRawPointer?
    private var rowCapacity = 0
    private var units: UnsafeMutablePointer<ShapingUnit>?
    private var unitCapacity = 0

    init(allocate: @escaping (Int) -> UnsafeMutableRawPointer? = { malloc($0) }) { self.allocate = allocate }

    func prepare(columns count: Int) -> ShapingRowBuffers? {
        guard count > 0, let width = UInt16(exactly: count) else { return nil }
        let column = MemoryLayout<RunColumn>.self, span = MemoryLayout<RunSpan>.self
        if Int(width) > rowCapacity {
            let next = max(count, rowCapacity + rowCapacity / 2)
            guard let replacement = allocate(next * (column.stride + span.stride)) else { return nil }
            free(rows)
            rows = replacement
            rowCapacity = next
        }
        let columns = rows!.bindMemory(to: RunColumn.self, capacity: rowCapacity)
        let spans = rows!.advanced(by: rowCapacity * column.stride).bindMemory(to: RunSpan.self, capacity: rowCapacity)
        return .init(columns: columns, spans: spans)
    }

    func prepare(scalars count: Int) -> UnsafeMutablePointer<ShapingUnit>? {
        guard count > 0 else { return nil }
        if count > unitCapacity {
            let next = max(count, unitCapacity + unitCapacity / 2)
            let (bytes, overflow) = next.multipliedReportingOverflow(by: MemoryLayout<ShapingUnit>.stride)
            guard !overflow, let replacement = allocate(bytes) else { return nil }
            free(units)
            units = replacement.bindMemory(to: ShapingUnit.self, capacity: next)
            unitCapacity = next
        }
        return units
    }

    deinit {
        free(rows)
        free(units)
    }
}
