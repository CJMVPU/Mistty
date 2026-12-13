private nonisolated struct SelectionScalars {
    let values: UnsafeBufferPointer<UInt32>
    var low: UInt64 = 0
    var high: UInt64 = 0

    init(_ query: ContentQuery) {
        values = .init(start: query.scalars, count: query.count)
        for value in values where value < 128 {
            if value < 64 { low |= 1 << value } else { high |= 1 << (value - 64) }
        }
    }

    func contains(_ value: UInt32) -> Bool {
        if value < 64 { return low & (1 << value) != 0 }
        if value < 128 { return high & (1 << (value - 64)) != 0 }
        return values.contains(value)
    }
}

// Scans a borrowed mapping until a page edge. Restoring a cold page has the
// same lifetime as a normal screen read. No per-cell call crosses the bridge.
nonisolated struct ScreenContentSelection {
    private enum Kind: UInt8 { case word, between, line, all, output, semanticOutput, semanticInput, semanticPrompt }

    typealias Span = (start: PagePosition, end: PagePosition)
    private let query: ContentQuery
    private let scalars: SelectionScalars
    private var rows: ScreenContentRows

    init(query: ContentQuery) {
        self.query = query
        rows = ScreenContentRows(reader: query.reader)
        scalars = SelectionScalars(query)
    }

    static func all(in view: SurfaceTextView, from start: PagePosition, through end: PagePosition) -> Span? {
        let whitespace: [UInt32] = [0, 32, 9]
        return whitespace.withUnsafeBufferPointer { bytes in
            var content = Self(query: .init(chain: view.grid.pointee.pages, reader: view.pages.reader,
                                            scalars: bytes.baseAddress, count: bytes.count, kind: Kind.all.rawValue,
                                            trim: false, semantic: false))
            return content.trimmed(start, end)
        }
    }

    mutating func select(from start: PagePosition, to end: PagePosition) -> Span? {
        switch Kind(rawValue: query.kind)! {
        case .word: return word(at: start)
        case .between: return between(start, end)
        case .line: return line(at: start)
        case .all: return trimmed(start, end)
        case .output: return output(at: start)
        case .semanticOutput: return semantic(at: start, kind: .output)
        case .semanticInput: return semantic(at: start, kind: .input)
        case .semanticPrompt: return semantic(at: start, kind: .prompt)
        }
    }

    private func column(_ row: PagePosition, _ index: Int) -> PagePosition {
        PagePosition(node: row.node, y: row.y, x: UInt16(index), garbage: false)
    }

    private func adjacent(_ position: PagePosition, forward: Bool) -> PagePosition? {
        var next = position
        return next.moveRows(1, dimensions: rows.dimensions, forward: forward) == 0 ? next : nil
    }

    // The old cell iterator bounds the final row. Some uses additionally
    // bound its last column (word dragging), while line trimming visits the
    // full final row, including blanks left by shell semantic transitions.
    private mutating func find(
        _ start: PagePosition, _ end: PagePosition, forward: Bool, wholeLastRow: Bool = false,
        where predicate: (UInt64) -> Bool
    ) -> PagePosition? {
        var current = start
        var first = Int(start.x)
        while true {
            let data = rows.row(current)
            let lastRow = current.node == end.node && current.y == end.y
            let edge = forward ? data.count - 1 : 0
            let last = lastRow && !wholeLastRow ? Int(end.x) : edge
            var index = first
            while forward ? index <= last : index >= last {
                if predicate(data.cells[index]) { return column(current, index) }
                index += forward ? 1 : -1
            }
            guard !lastRow, let next = adjacent(current, forward: forward) else { return nil }
            current = next
            first = forward ? 0 : Int(PageDimensions(next.node!, offset: rows.dimensions).columns) - 1
        }
    }

    private mutating func trimmed(_ first: PagePosition, _ last: PagePosition) -> Span? {
        let whitespace = scalars
        func written(_ cell: UInt64) -> Bool {
            let value = ContentRow.scalar(cell)
            return value != 0 && !whitespace.contains(value)
        }
        guard let start = find(first, last, forward: true, wholeLastRow: true, where: written),
              let end = find(last, first, forward: false, wholeLastRow: true, where: written) else { return nil }
        return (start, end)
    }

    private mutating func line(at pin: PagePosition) -> Span? {
        let clicked = rows.row(pin)
        let state = query.semantic ? ContentRow.semantic(clicked.cells[Int(pin.x)]) : nil
        let start = lineStart(pin, state: state)
        var current = pin
        var first = Int(pin.x)
        var last = column(pin, 0)
        while true {
            let data = rows.row(current)
            if let state, let boundary = (first..<data.count).first(where: { ContentRow.semantic(data.cells[$0]) != state }) {
                if boundary > 0 { last = column(current, boundary - 1) }
                break
            }
            last = column(current, data.count - 1)
            if !data.wraps { break }
            guard let next = adjacent(current, forward: true) else { return nil }
            current = next
            first = 0
        }
        return query.trim ? trimmed(start, last) : (start, last)
    }

    private mutating func lineStart(_ pin: PagePosition, state: SelectionContent?) -> PagePosition {
        var current = pin
        var first = Int(pin.x)
        var start = column(pin, 0)
        while true {
            let data = rows.row(current)
            if let state {
                var index = first
                while index >= 0 {
                    if ContentRow.semantic(data.cells[index]) != state { return start }
                    start = column(current, index)
                    index -= 1
                }
            } else { start = column(current, 0) }
            guard let prior = adjacent(current, forward: false) else { return start }
            let previous = rows.row(prior)
            guard previous.wraps else { return start }
            current = prior
            first = previous.count - 1
        }
    }

    private mutating func wordScalar(_ data: ContentRow, x: Int, position: PagePosition) -> UInt32 {
        let cell = data.cells[x]
        switch ContentRow.width(cell) {
        case 2: return x > 0 ? ContentRow.scalar(data.cells[x - 1]) : 0
        case 3:
            guard let next = adjacent(position, forward: true) else { return 0 }
            let owner = rows.row(next).cells[0]
            return ContentRow.width(owner) == 1 ? ContentRow.scalar(owner) : 0
        default: return ContentRow.scalar(cell)
        }
    }

    private mutating func word(at pin: PagePosition) -> Span? {
        let data = rows.row(pin)
        let value = wordScalar(data, x: Int(pin.x), position: pin)
        guard value != 0 else { return nil }
        let boundary = scalars.contains(value)
        let end = wordEdge(pin, forward: true, boundary: boundary)
        return (wordEdge(pin, forward: false, boundary: boundary), end)
    }

    private mutating func wordEdge(_ pin: PagePosition, forward: Bool, boundary: Bool) -> PagePosition {
        var current = pin
        var index = Int(pin.x) + (forward ? 1 : -1)
        var edge = column(pin, Int(pin.x))
        while true {
            let data = rows.row(current)
            while index >= 0 && index < data.count {
                let value = wordScalar(data, x: index, position: current)
                guard value != 0 && scalars.contains(value) == boundary else { return edge }
                edge = column(current, index)
                index += forward ? 1 : -1
            }
            if forward && !data.wraps { return edge }
            guard let next = adjacent(current, forward: forward) else { return edge }
            let nextRow = rows.row(next)
            if !forward && !nextRow.wraps { return edge }
            current = next
            index = forward ? 0 : nextRow.count - 1
        }
    }

    private mutating func between(_ start: PagePosition, _ end: PagePosition) -> Span? {
        let forward = start.precedes(end)
        var current = start
        while var candidate = find(current, end, forward: forward, where: { ContentRow.scalar($0) != 0 || ContentRow.width($0) >= 2 }) {
            if let span = word(at: candidate) { return span }
            if candidate.node == end.node && candidate.y == end.y && candidate.x == end.x { break }
            guard candidate.wrap(1, dimensions: rows.dimensions, forward: forward) else { break }
            current = candidate
        }
        return nil
    }

    private var bottom: PagePosition {
        let page = query.chain.last!
        let size = PageDimensions(page, offset: rows.dimensions)
        return PagePosition(node: page, y: UInt16(size.rows - 1), x: UInt16(size.columns - 1), garbage: false)
    }

    private func beforePrompt(_ prompt: PagePosition) -> PagePosition? {
        guard let prior = adjacent(prompt, forward: false) else { return nil }
        return column(prior, Int(PageDimensions(prior.node!, offset: rows.dimensions).columns) - 1)
    }

    private mutating func output(at pin: PagePosition) -> Span? {
        guard ContentRow.semantic(rows.row(pin).cells[Int(pin.x)]) == .output else { return nil }
        var prompts = ScreenPrompts(reader: query.reader)
        var cursor: PagePosition? = pin
        if let previous = prompts.next(from: &cursor, forward: false) { return semantic(at: previous, kind: .output) }
        cursor = pin
        guard let prompt = prompts.next(from: &cursor, forward: true), let limit = beforePrompt(prompt) else { return nil }
        let first = PagePosition(node: query.chain.first!, y: 0, x: 0, garbage: false)
        return (first, find(limit, first, forward: false, where: { ContentRow.scalar($0) != 0 }) ?? first)
    }

    // A command can contain continuation prompts inside its input. An empty
    // cell defaults to output, but contributes text only after output starts.
    private mutating func semantic(at pin: PagePosition, kind: SelectionContent) -> Span? {
        var prompts = ScreenPrompts(reader: query.reader)
        var cursor: PagePosition? = pin
        _ = prompts.next(from: &cursor, forward: true)
        let end = prompts.next(from: &cursor, forward: true).flatMap(beforePrompt) ?? bottom
        if kind == .prompt {
            var start = pin
            start.x = 0
            guard var boundary = find(pin, end, forward: true, where: { ContentRow.semantic($0) == .output }) else { return (start, end) }
            if boundary.node == pin.node && boundary.y == pin.y && boundary.x == pin.x { return (start, pin) }
            _ = boundary.wrap(1, dimensions: rows.dimensions, forward: false)
            return (start, boundary)
        }
        let start: PagePosition?
        if kind == .input {
            start = find(pin, end, forward: true, where: { ContentRow.semantic($0) != .prompt })
            if let start, ContentRow.semantic(rows.row(start).cells[Int(start.x)]) != .input { return nil }
        } else {
            start = find(pin, end, forward: true, where: { ContentRow.semantic($0) == .output && ContentRow.scalar($0) != 0 })
        }
        guard let start else { return nil }
        let limit = find(start, end, forward: true, where: { kind == .input ? ContentRow.semantic($0) == .output : ContentRow.semantic($0) != .output }) ?? end
        let last = find(limit, start, forward: false, where: { kind == .input ? ContentRow.semantic($0) == .input : ContentRow.semantic($0) == .output && ContentRow.scalar($0) != 0 })
        return (start, last ?? start)
    }
}
