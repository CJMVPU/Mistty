// Each page has its own style/link tables. Only blank rows and blank cells
// carry into the next page; wrappers and styles close before the page returns.
nonisolated struct TerminalStyledPage {
    let page: TerminalPageText
    let styleItems: UnsafeRawPointer
    let linkItems: UnsafeRawPointer
    let links: PageCellMap<UInt16>
    let palette: UnsafePointer<UInt32>?
    let foreground: UInt32
    let background: UInt32
    let html: Bool

    private struct State {
        var style = TerminalExportStyle()
        var styleID = 0
        var link: UInt16 = 0
        var cache: PageExportStyleCache
    }

    private func header(_ out: inout PageTextOutput) throws {
        if html {
            try out.literal("<div style=\"font-family: monospace; white-space: pre;", at: 0)
            if background < 0x1000000 {
                try out.literal("background-color: #", at: 0)
                try out.hexRGB(background, separator: nil, at: 0)
                try out.byte(59, at: 0)
            }
            if foreground < 0x1000000 {
                try out.literal("color: #", at: 0)
                try out.hexRGB(foreground, separator: nil, at: 0)
                try out.byte(59, at: 0)
            }
            try out.literal("\">", at: 0)
        } else {
            if foreground < 0x1000000 {
                try out.literal("\u{1b}]10;rgb:", at: 0)
                try out.hexRGB(foreground, separator: 47, at: 0)
                try out.literal("\u{1b}\\", at: 0)
            }
            if background < 0x1000000 {
                try out.literal("\u{1b}]11;rgb:", at: 0)
                try out.hexRGB(background, separator: 47, at: 0)
                try out.literal("\u{1b}\\", at: 0)
            }
        }
    }

    private func closeStyle(_ out: inout PageTextOutput) throws {
        try out.literal(html ? "</div>" : "\u{1b}[0m", at: out.last)
    }

    @inline(never)
    private func updateStyle(_ word: UInt64, point: UInt64, state: inout State, out: inout PageTextOutput) throws {
        let tag = word & CellWord.contentTag
        let id = tag < 2 ? Int(CellWord.style(word)) : -1
        if id == state.styleID && id >= 0 { return }
        let next: TerminalExportStyle
        if id < 0 {
            let payload = word >> CellWord.contentShift & (tag == 2 ? 255 : 0xffffff)
            next = .init(background: payload << 8 | (tag - 1))
        } else {
            next = id == 0 ? .init() : .init(styleItems + id * PageStyleKeys().stride)
        }
        let compare = id < 0 || state.styleID < 0
        state.styleID = id
        if compare && state.style == next { return }
        let empty = TerminalExportStyle()
        if state.style != empty && (html || next == empty) { try closeStyle(&out) }
        state.style = next
        if next != empty { try state.cache.open(next, id: id, page: self, point: point, out: &out) }
    }

    @inline(never)
    private func updateLink(_ id: UInt16, point: UInt64, state: inout State, out: inout PageTextOutput) throws {
        guard id != state.link else { return }
        if state.link != 0 { try out.literal("</a>", at: out.last) }
        state.link = id
        if id == 0 { return }
        let link = (linkItems + Int(id) * MemoryLayout<PhysicalHyperlinkItem>.stride).load(as: PhysicalHyperlinkEntry.self)
        let uri = (page.memory + Int(link.uri_offset)).assumingMemoryBound(to: UInt8.self)
        try out.literal("<a href=\"", at: point)
        // Historical clipboard HTML escapes the URI byte by byte. In
        // particular non-ASCII UTF-8 bytes become separate numeric entities.
        for index in 0..<link.uri_length { try out.htmlScalar(UInt32(uri[index]), at: point) }
        try out.literal("\">", at: point)
    }

    private func emitScalar(_ scalar: UInt32, point: UInt64, out: inout PageTextOutput) throws {
        var value = scalar
        if let ranges = page.ranges, let replace = page.replacement {
            for i in (0..<page.rangeCount).reversed() where ranges[2 * i] & 0x1fffff <= scalar && scalar <= ranges[2 * i + 1] & 0x1fffff {
                var length = 0
                if let bytes = replace(page.context, i, &value, &length) {
                    if !html { try out.append(bytes, count: length, at: point); return }
                    var codec = UTF8()
                    var input = UnsafeBufferPointer(start: bytes, count: length).makeIterator()
                    while case .scalarValue(let cp) = codec.decode(&input) { try out.htmlScalar(cp.value, at: point) }
                    return
                }
                break
            }
        }
        if html { try out.htmlScalar(value, at: point) } else { try out.scalar(value, at: point) }
    }

    @inline(never)
    private func row(_ cells: UnsafePointer<UInt64>, range: Range<Int>, index: Int, options: inout PageTextOptions,
                     state: inout State, out: inout PageTextOutput) throws {
        var indexInRow = range.lowerBound
        while indexInRow < range.upperBound {
            let column = indexInRow
            let cell = cells + column
            let word = cell.pointee
            if page.ranges == nil && options.blankCells == 0 && Int(CellWord.style(word)) == state.styleID &&
               word & (CellWord.contentTag | CellWord.wide | (0x1fff80 << CellWord.contentShift)) == 0 &&
               (!html || (state.link == 0 && word & CellWord.hyperlink == 0)) && column + 2 < range.upperBound {
                let next = try out.styledASCII(cells, from: column, end: range.upperBound, row: index, style: state.styleID, html: html)
                if next > column { indexInRow = next; continue }
            }
            indexInRow += 1
            if word & CellWord.wide >= 2 << 42 { continue }
            let tag = word & CellWord.contentTag
            let cp = tag < 2 ? UInt32(truncatingIfNeeded: word >> CellWord.contentShift) & 0x1fffff : 0
            // Explicit spaces participate in styled output, including when
            // trim is enabled. Only untouched narrow cells defer a space.
            if tag < 2 && cp == 0 && word & CellWord.wide == 0 && CellWord.style(word) == 0 {
                options.blankCells += 1
                continue
            }
            if options.blankCells > 0 {
                try out.spaces(options.blankCells, before: column, row: index, width: Int(options.columns))
                options.blankCells = 0
            }
            let point = UInt64(index) << 32 | UInt64(column)
            if tag >= 2 || Int(CellWord.style(word)) != state.styleID {
                try updateStyle(word, point: point, state: &state, out: &out)
            }
            if html && (state.link != 0 || word & CellWord.hyperlink != 0) {
                let id = word & CellWord.hyperlink == 0 ? 0 : links.lookup(UInt32(UnsafeRawPointer(cell) - page.memory)) ?? 0
                try updateLink(id, point: point, state: &state, out: &out)
            }
            if cp == 0 { try out.byte(32, at: point); continue }
            if page.ranges == nil {
                if html {
                    try out.htmlScalar(cp, at: point)
                } else if cp < 128 {
                    try out.byte(UInt8(cp), at: point)
                } else {
                    try out.scalar(cp, at: point)
                }
            } else {
                try emitScalar(cp, point: point, out: &out)
            }
            if tag == 1, let suffix = page.graphemes.lookup(UInt32(UnsafeRawPointer(cell) - page.memory)) {
                let extra = (page.memory + Int(suffix.offset)).assumingMemoryBound(to: UInt32.self)
                for i in 0..<suffix.count { try emitScalar(extra[i] & 0x1fffff, point: point, out: &out) }
            }
        }
    }

    func format(_ options: inout PageTextOptions, out: inout PageTextOutput) throws {
        guard let selection = page.selection(options) else { return }
        try withUnsafeTemporaryAllocation(of: UInt8.self, capacity: PageExportStyleCache.capacity) { cache in
            var state = State(cache: .init(storage: cache.baseAddress!))
            try encode(selection, state: &state, options: &options, out: &out)
        }
    }

    private func encode(_ selection: (rows: ClosedRange<Int>, endX: Int), state: inout State,
                        options: inout PageTextOptions, out: inout PageTextOutput) throws {
        try header(&out)
        for index in selection.rows {
            let header = page.rows[index], cells = page.cells(in: header)
            guard let range = page.columns(cells, row: index, selection: selection, options: options) else { continue }
            guard CellWord.hasText(cells, in: range) else { options.blankRows += 1; continue }
            if options.blankRows > 0 {
                if state.style != TerminalExportStyle() {
                    try closeStyle(&out)
                    state.style = .init()
                    state.styleID = 0
                }
                let first = out.last
                for offset in 0..<options.blankRows {
                    let point = offset == 0 ? first : ((first >> 32) + UInt64(offset)) << 32
                    if !html { try out.byte(13, at: point) }
                    try out.byte(10, at: point)
                }
            }
            options.blankRows = !options.unwrap || header & (1 << 32) == 0 ? 1 : 0
            if !options.unwrap || header & (1 << 33) == 0 { options.blankCells = 0 }
            try row(cells, range: range, index: index, options: &options, state: &state, out: &out)
        }
        if state.style != TerminalExportStyle() { try closeStyle(&out) }
        if state.link != 0 { try out.literal("</a>", at: out.last) }
        if html {
            try out.literal("</div>", at: out.last)
            options.blankRows = max(0, options.blankRows - 1)
        }
    }
}
