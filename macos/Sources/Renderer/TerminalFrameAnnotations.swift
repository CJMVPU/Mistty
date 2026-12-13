/// Coordinates refer to the captured rows. No live page is followed here,
/// even if scrollback has already recycled the addresses in a search result.
nonisolated struct TerminalFrameAnnotations {
    struct Highlight: Equatable {
        let first, last: UInt16
        let selected: Bool
    }
    var highlights = [[Highlight]]()
    var links = [FrameLink]()

    init(_ frame: TerminalViewportFrame, search: PaneHighlights, mouse: FramePointer, pattern: PointerPattern?) {
        highlights = Array(repeating: [], count: frame.rows.count)
        if !search.matches.isEmpty || !search.selected.isEmpty {
            var starts = [UInt: Int]()
            for (index, row) in frame.rows.enumerated() where starts[row.position.node] == nil {
                starts[row.position.node] = index
            }
            project(search.selected, selected: true, starts: starts, frame: frame)
            project(search.matches, selected: false, starts: starts, frame: frame)
        }
        guard mouse.present && mouse.mods == 8 else { return }
        if frame.mouse.x == mouse.x && frame.mouse.y == mouse.y { links = frame.links }
        guard let pattern else { return }
        let point = UInt64(mouse.y) << 32 | UInt64(mouse.x)
        frame.scanLinks(pattern) { cells in
            guard cells.contains(point) else { return true }
            var last: UInt64?
            for cell in cells where last != cell {
                links.append(.init(x: UInt16(truncatingIfNeeded: cell), y: UInt32(cell >> 32)))
                last = cell
            }
            return false
        }
    }

    private mutating func project(_ chunks: [SearchPaintChunk], selected: Bool, starts: [UInt: Int], frame: TerminalViewportFrame) {
        var first = true
        for chunk in chunks {
            defer { first = chunk.last }
            let node = chunk.node
            guard let start = starts[node] else { continue }
            let row = frame.rows[start].position
            guard row.serial == chunk.serial else { continue }
            let base = start - Int(row.y)
            let lower = max(start, base + Int(chunk.start))
            let upper = min(frame.rows.count, base + Int(chunk.end))
            guard lower < upper else { continue }
            for index in lower..<upper {
                guard frame.rows[index].position.node == node else { break }
                let left = first && index == base + Int(chunk.start) ? chunk.left : 0
                let right = chunk.last && index + 1 == base + Int(chunk.end) ? chunk.right : frame.identity.columns - 1
                highlights[index].append(.init(first: left, last: right, selected: selected))
            }
        }
    }

    func rebuild(_ frame: TerminalViewportFrame, previous: TerminalViewportFrame?, last: Self?,
                 cells: TerminalCellRows, batch: CellBatch) -> Int8 {
        var batch = batch
        batch.full = batch.full || previous?.revision != frame.revision || last == nil
        var dirty = Array(repeating: batch.full, count: frame.rows.count)
        var sources = [RenderRowSource]()
        var marks = [FrameHighlight]()
        sources.reserveCapacity(frame.rows.count)
        for (index, row) in frame.rows.enumerated() {
            if !batch.full, let previous, let last {
                dirty[index] = previous.rows[index] !== row || previous.selection[index] != frame.selection[index] ||
                    last.highlights[index] != highlights[index]
            }
            let selected = frame.selection[index]
            sources.append(.init(words: row.text.cells, styles: row.styles.map { UnsafeRawPointer($0) },
                                 marks: row.text.tails, highlights: nil, count: row.text.columns, match_count: highlights[index].count,
                                 first: selected.map { Int32($0.lowerBound) } ?? -1, last: selected.map { Int32($0.upperBound) } ?? -1,
                                 prompt: row.prompt))
            for match in highlights[index] {
                marks.append(.init(first: match.first, last: match.last, tag: match.selected ? 1 : 0))
            }
        }
        if !batch.full {
            for link in links { dirty[Int(link.y)] = true }
            if let last { for link in last.links { dirty[Int(link.y)] = true } }
        }
        return marks.withUnsafeBufferPointer { marks in
            var index = 0
            for y in sources.indices where sources[y].match_count > 0 {
                sources[y].highlights = marks.baseAddress! + index
                index += sources[y].match_count
            }
            return sources.withUnsafeBufferPointer { descriptors in
                batch.source = descriptors.baseAddress
                return links.withUnsafeBufferPointer { points in
                    batch.links = points.baseAddress
                    batch.link_count = points.count
                    return dirty.withUnsafeMutableBufferPointer { flags in
                        batch.dirty = flags.baseAddress
                        return frame.palette.withUnsafeBufferPointer { colors in
                            batch.palette = colors.baseAddress
                            return cells.composer?.rebuild(cells, batch: batch) ?? -1
                        }
                    }
                }
            }
        }
    }
}
