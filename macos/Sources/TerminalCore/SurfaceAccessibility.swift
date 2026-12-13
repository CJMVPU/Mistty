import Foundation

/// The AppKit surface owns the immutable document and sparse UTF-16 index.
/// Every key is a value. Page addresses retained in keys are never dereferenced.
nonisolated final class SurfaceAccessibility {
    struct Snapshot {
        let text: String
        let cocoaText: NSString
        let visibleRange: NSRange
        let selectedRanges: [NSRange]
        let revision: UInt64
        let textRevision: UInt64
    }
    typealias Position = ScreenIdentity.Position
    typealias Content = ScreenIdentity.Content
    private struct Region {
        let firstRow, lastRow, firstColumn, lastColumn: Int
        let rectangle: Bool
    }
    private struct Location: Equatable {
        let viewport: Position
        let start, end: Position?
        let rectangle: Bool
    }
    // Adjacent cells with equal width and UTF-16 length share a run. A
    // hard newline has width zero. Range-only reads never fault a history page.
    private struct Run {
        let row, x, width, units, offset: Int
        var count: Int
    }

    private var content: Content?
    private var location: Location?
    private var runs: [Run] = []
    private(set) var snapshot: Snapshot?
    #if CGHOSTTY_TESTING
    private(set) var captureCount = 0
    #endif

    func update(_ read: SurfaceTextRead) {
        let view = read.view, grid = view.grid.pointee
        let document = Content(read)
        let viewport = read.viewport
        let selection = view.selection
        let positions = Location(viewport: Position(viewport), start: selection.start.map { Position($0.pointee.coordinates) },
                                 end: selection.end.map { Position($0.pointee.coordinates) }, rectangle: selection.rectangle)
        guard document != content || positions != location else { return }
        var revision = (snapshot?.revision ?? 0) &+ 1
        if revision == 0 { revision = 1 }
        let text: String, cocoa: NSString, textRevision: UInt64
        if document != content || snapshot == nil {
            text = capture(view)
            cocoa = text as NSString
            textRevision = revision
            #if CGHOSTTY_TESTING
            captureCount += 1
            #endif
        } else {
            text = snapshot!.text
            cocoa = snapshot!.cocoaText
            textRevision = snapshot!.textRevision
        }
        func region(_ start: PagePosition, _ end: PagePosition, rectangle: Bool) -> Region {
            let dim = view.pages.reader.pointee.dimensions
            return Region(firstRow: start.absoluteRow(last: grid.pages.last!, total: grid.total_rows, dimensions: dim),
                          lastRow: end.absoluteRow(last: grid.pages.last!, total: grid.total_rows, dimensions: dim),
                          firstColumn: Int(start.x), lastColumn: Int(end.x), rectangle: rectangle)
        }
        let visibleBounds = read.bounds(.viewport)!
        let visible = ranges(in: region(visibleBounds.start, visibleBounds.end, rectangle: false))
        let selectionRanges: [NSRange]
        if let selected = read.bounds(.selection) {
            var end = selected.end
            if !selected.rectangle {
                var rows = ScreenContentRows(reader: view.pages.reader)
                if ContentRow.width(rows.row(end).cells[Int(end.x)]) == 3 {
                    var next = end
                    if next.moveRows(1, dimensions: rows.dimensions, forward: true) == 0 {
                        end = next
                        end.x = 0
                    }
                }
            }
            selectionRanges = ranges(in: region(selected.start, end, rectangle: selected.rectangle))
        } else { selectionRanges = [] }
        let visibleRange = visible.first.map { NSRange(location: $0.location, length: NSMaxRange(visible.last!) - $0.location) }
            ?? NSRange(location: cocoa.length, length: 0)
        content = document
        location = positions
        snapshot = Snapshot(text: text, cocoaText: cocoa, visibleRange: visibleRange, selectedRanges: selectionRanges,
                            revision: revision, textRevision: textRevision)
    }

    private func ranges(in region: Region) -> [NSRange] {
        var low = 0, high = runs.count
        while low < high {
            let middle = low + (high - low) / 2
            if runs[middle].row < region.firstRow { low = middle + 1 } else { high = middle }
        }
        var result: [NSRange] = []
        for run in runs[low...] {
            if run.row > region.lastRow { break }
            if run.width == 0 {
                if !region.rectangle && run.row < region.lastRow { result.append(NSRange(location: run.offset, length: 1)) }
                continue
            }
            let left = region.rectangle || run.row == region.firstRow ? region.firstColumn : 0
            let right = region.rectangle || run.row == region.lastRow ? region.lastColumn + 1 : Int(UInt16.max) + 1
            let start = max(left, run.x), end = min(right, run.x + run.width * run.count)
            guard start < end else { continue }
            let first = (start - run.x) / run.width, last = (end - 1 - run.x) / run.width + 1
            result.append(.init(location: run.offset + first * run.units, length: (last - first) * run.units))
        }
        result.sort { $0.location < $1.location }
        var merged: [NSRange] = []
        for range in result {
            if let last = merged.last, NSMaxRange(last) == range.location {
                merged[merged.count - 1].length += range.length
            } else { merged.append(range) }
        }
        return merged
    }

    private func capture(_ view: SurfaceTextView) -> String {
        var text: [UInt16] = []
        text.reserveCapacity(view.grid.pointee.total_rows * min(Int(view.grid.pointee.cols), 64))
        func appendScalar(_ scalar: UInt32) {
            if scalar < 0x10000 { text.append(UInt16(scalar)); return }
            let supplementary = scalar - 0x10000
            text.append(UInt16(0xd800 + (supplementary >> 10)))
            text.append(UInt16(0xdc00 + (supplementary & 0x3ff)))
        }
        var offset = 0, absoluteRow = 0
        var newlines = 0, firstNewline = 0
        var blanks: [(row: Int, column: Int, count: Int)] = []
        runs.removeAll(keepingCapacity: true)
        func record(row: Int, x: Int, width: Int, units: Int, count: Int = 1) {
            if let last = runs.last, width > 0, last.row == row, last.width == width, last.units == units,
               last.x + last.width * last.count == x, last.offset + last.units * last.count == offset {
                runs[runs.count - 1].count += count
            } else {
                runs.append(Run(row: row, x: x, width: width, units: units, offset: offset, count: count))
            }
            offset += units * count
        }
        func newline() {
            if newlines == 0 { firstNewline = absoluteRow }
            newlines += 1
        }
        func capturePage(_ pointer: UnsafeMutablePointer<PhysicalPageHeader>) {
            let page = pointer.pointee
            let memory = page.memory.memory!
            let graphemes = PageGraphemes(base: memory, layout: page.grapheme_map)
            for y in 0..<Int(page.size.rows) {
                defer { absoluteRow += 1 }
                let header = page.rowHeaders[y]
                let cells = (memory + Int(UInt32(truncatingIfNeeded: header))).assumingMemoryBound(to: UInt64.self)
                let row = ContentRow(cells: cells, count: Int(page.size.cols), header: header)
                guard row.hasText else { newline(); continue }
                if newlines > 0 {
                    for index in 0..<newlines {
                        text.append(10)
                        record(row: firstNewline + index, x: 0, width: 0, units: 1)
                    }
                    newlines = 0
                }
                if !row.continuesWrap { blanks.removeAll(keepingCapacity: true) }
                var column = 0
                while column < row.count {
                    let x = column, cell = cells[x], width = ContentRow.width(cell)
                    column += 1
                    guard width < 2 else { continue }
                    let cp = ContentRow.scalar(cell)
                    guard cp != 0 else {
                        while column < row.count && ContentRow.width(cells[column]) < 2 && ContentRow.scalar(cells[column]) == 0 { column += 1 }
                        blanks.append((absoluteRow, x, column - x))
                        continue
                    }
                    if !blanks.isEmpty {
                        for blank in blanks {
                            text.append(contentsOf: repeatElement(32, count: blank.count))
                            record(row: blank.row, x: blank.column, width: 1, units: 1, count: blank.count)
                        }
                        blanks.removeAll(keepingCapacity: true)
                    }
                    appendScalar(cp)
                    var units = cp > 0xffff ? 2 : 1
                    if cell & CellWord.contentTag == 1,
                       let tail = graphemes.lookup(UInt32(UnsafeRawPointer(cells + x) - UnsafeRawPointer(memory))) {
                        let extra = (memory + Int(tail.offset)).assumingMemoryBound(to: UInt32.self)
                        for index in 0..<tail.count {
                            let cp = extra[index] & 0x1fffff
                            appendScalar(cp)
                            units += cp > 0xffff ? 2 : 1
                        }
                    }
                    record(row: absoluteRow, x: x, width: width == 1 ? 2 : 1, units: units)
                }
                if !row.wraps { newline() }
            }
        }
        var node = view.grid.pointee.pages.first
        let reader = view.pages.reader.pointee
        while let current = node {
            if reader.withPreservedPage(current, allocator: view.pages.allocator, read: capturePage) == nil {
                capturePage(reader.page(current))
            }
            node = current.pointee.next
        }
        runs.sort { ($0.row, $0.offset) < ($1.row, $1.offset) }
        return String(decoding: text, as: UTF16.self)
    }
}
