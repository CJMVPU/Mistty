// A page and the per-byte coordinates published while it is borrowed use the
// same node identity, even if cold bytes are decoded into a temporary mapping.
nonisolated extension PhysicalPageHeader {
    func format(_ region: inout PageTextOptions, to sink: ExportSink) -> Bool {
        region.columns = size.cols
        region.rows = size.rows
        if region.startX != 0 || region.startY != 0 {
            region.blankRows = 0
            region.blankCells = 0
        }
        let base = memory.memory!
        let page = TerminalPageText(context: sink.context!, memory: base, rows: rowHeaders, ranges: sink.ranges,
                                    rangeCount: sink.rangeCount, graphemes: .init(base: base, layout: grapheme_map),
                                    replacement: sink.replacement)
        let write: PageTextSink = { sink.writeBatch($0, positions: $1, count: $2) }
        guard sink.format != 0 else { return page.format(&region, write: write) }
        let styled = TerminalStyledPage(page: page, styleItems: base + Int(styles.items), linkItems: base + Int(hyperlink_set.items),
                                        links: .init(base: base, layout: hyperlink_map), palette: sink.palette,
                                        foreground: sink.foreground, background: sink.background, html: sink.format == 2)
        return PageTextOutput.stream(trackPoints: region.trackPoints, previousPoint: region.previousPoint,
                                     write: write) { try styled.format(&region, out: &$0) }
    }
}

nonisolated extension ExportPages {
    func format(from top: PagePosition, through bottom: PagePosition, options: PageTextOptions, to sink: ExportSink) -> Bool {
        var region = options
        var current = top.node
        while let page = current {
            let first = page == top.node
            let last = page == bottom.node
            if first && last && top.y > bottom.y { return true }
            region.startY = first ? top.y : 0
            region.endY = last ? bottom.y : .max
            region.startX = first || region.rectangle ? top.x : 0
            region.endX = last || region.rectangle ? bottom.x : .max
            func write(_ header: UnsafeMutablePointer<PhysicalPageHeader>) -> Bool {
                if let map = sink.map, !map.pointee.begin(page) { return false }
                return header.pointee.format(&region, to: sink)
            }
            // If snapshot allocation fails the formatter may restore the live page.
            let written = reader.pointee.withPreservedPage(page, allocator: allocator, read: write) ?? write(reader.pointee.page(page))
            guard written else { return false }
            if last { break }
            current = page.pointee.next
        }
        return true
    }
}
