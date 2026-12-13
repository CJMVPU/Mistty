import Foundation

// The view and its positions are valid only while the surface holds the
// terminal lock. A completed read owns its string and its viewport geometry.
nonisolated struct SurfaceTextRead {
    enum Kind { case selection, word, viewport, screen }
    struct Snapshot {
        let text: String
        let viewportCellRange: NSRange
        let topLeft: CGPoint
    }

    let view: SurfaceTextView
    var hasSelection: Bool { view.selection.start != nil }
    private var grid: ScreenGridStorage { view.grid.pointee }
    private var dimensions: Int { view.pages.reader.pointee.dimensions }
    private var first: PagePosition { .init(node: grid.pages.first, y: 0, x: 0, garbage: false) }

    var viewport: PagePosition {
        switch ScreenViewport.Mode(rawValue: grid.viewport)! {
        case .active: PagePosition.locate(edge: grid.pages.last!, distance: UInt(grid.rows), fromEnd: true, dimensions: dimensions)!
        case .top: first
        case .pin: grid.viewport_pin.pointee.coordinates
        }
    }

    private func bottom(from start: PagePosition) -> PagePosition {
        var bottom = start
        precondition(bottom.moveRows(UInt(grid.rows - 1), dimensions: dimensions, forward: true) == 0)
        bottom.x = UInt16(PageDimensions(bottom.node!, offset: dimensions).columns - 1)
        return bottom
    }

    func bounds(_ kind: Kind) -> (start: PagePosition, end: PagePosition, rectangle: Bool)? {
        switch kind {
        case .selection:
            guard let first = view.selection.start, let last = view.selection.end else { return nil }
            var start = first.pointee.coordinates, end = last.pointee.coordinates
            _ = ScreenSelection.normalize(top: &start, bottom: &end, rectangle: view.selection.rectangle, dimensions: dimensions)
            return (start, end, view.selection.rectangle)
        case .word:
            var hit = viewport
            guard view.mouse_y < grid.rows, view.mouse_x < grid.cols,
                  hit.moveRows(UInt(view.mouse_y), dimensions: dimensions, forward: true) == 0,
                  UInt(view.mouse_x) < PageDimensions(hit.node!, offset: dimensions).columns else { return nil }
            hit.x = view.mouse_x
            var word = ScreenContentSelection(query: ContentQuery(chain: grid.pages, reader: view.pages.reader,
                                                                  scalars: view.word_chars, count: view.word_count,
                                                                  kind: 0, trim: true, semantic: false))
            guard let span = word.select(from: hit, to: hit) else { return nil }
            return (span.start, span.end, false)
        case .viewport:
            let start = viewport
            return (start, bottom(from: start), false)
        case .screen:
            let node = grid.pages.last!
            let size = PageDimensions(node, offset: dimensions)
            return (first, .init(node: node, y: UInt16(size.rows - 1), x: UInt16(size.columns - 1), garbage: false), false)
        }
    }

    func snapshot(_ kind: Kind) -> Snapshot? {
        guard let bounds = bounds(kind) else { return nil }
        var bytes: [UInt8] = []
        let options = PageTextOptions(columns: 0, rows: 0, rectangle: bounds.rectangle, unwrap: true, trim: false)
        let success = withUnsafeMutablePointer(to: &bytes) { buffer in
            var sink = ExportSink()
            sink.context = UnsafeMutableRawPointer(buffer)
            sink.write = { context, bytes, _, count in
                context!.assumingMemoryBound(to: [UInt8].self).pointee.append(contentsOf: UnsafeBufferPointer(start: bytes, count: count))
                return true
            }
            return view.pages.format(from: bounds.start, through: bounds.end, options: options, to: sink)
        }
        guard success, let text = String(bytes: bytes, encoding: .utf8) else { return nil }
        let top = viewport, last = bottom(from: top)
        guard !bounds.end.precedes(top), !last.precedes(bounds.start) else {
            return Snapshot(text: text, viewportCellRange: NSRange(location: 0, length: 0), topLeft: CGPoint(x: -1, y: -1))
        }
        let start = bounds.start.precedes(top) ? top : bounds.start
        let end = last.precedes(bounds.end) ? last : bounds.end
        let y = top.rowDistance(to: start, dimensions: dimensions)
        let offset = y * Int(grid.cols) + Int(start.x)
        let through = top.rowDistance(to: end, dimensions: dimensions) * Int(grid.cols) + Int(end.x)
        let point = CGPoint(x: Double(Int(start.x) * Int(view.cell_width) + Int(view.left)) / Double(view.scale_x),
                            y: Double((y + 1) * Int(view.cell_height) - Int(view.baseline) + Int(view.top)) / Double(view.scale_y))
        return Snapshot(text: text, viewportCellRange: NSRange(location: offset, length: through - offset + 1), topLeft: point)
    }
}

nonisolated extension TrackedPinSlot {
    var coordinates: PagePosition {
        .init(node: node?.assumingMemoryBound(to: ScreenPageLinks.self), y: y, x: x, garbage: garbage)
    }
}
