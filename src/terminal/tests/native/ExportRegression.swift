import CryptoKit
import Foundation

enum ExportRegression {
    private struct Fixture: Decodable {
        enum Kind: String, Decodable { case page, list, doc }
        enum Format: String, Decodable { case plain, vt, html }
        let name: String
        let size: [UInt16]
        let input: String
        let crossPage: Bool?
        let kind: Kind
        let format: Format
        let palette, colors, unwrap, trim, rectangle, noContent: Bool?
        let bounds, leading, tail: [Int]?
        let extra: Set<TerminalDocumentExport.Section>?
        let directory: String?
        let rules: [String]?
        let repeatText: Int?
        let splits: Int?
        let cold, roundTrip, seed, continuation, longLink: Bool?
        let limit, pinCount, count: Int?
        let fail: Bool?
        let expected, hash, pins: String?
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func run(_ directory: URL) throws {
        let data = try Data(contentsOf: directory.appendingPathComponent("export.json"))
        let cases = try JSONDecoder().decode([Fixture].self, from: data)
        try check(cases.count == 171 && Set(cases.map(\.name)).count == 108, "Incomplete formatter fixtures")
        var errors = [String]()
        for chunk in [4096, 1] {
            var previous = Data()
            for (index, fixture) in cases.enumerated() {
                let label = "\(index) \(fixture.name) chunk \(chunk)"
                do {
                    let replay = try ReplayGrid(columns: fixture.size[0], rows: fixture.size[1], budget: 16_000_000)
                    let cursor = replay.grid.activeStorage.activeCursor
                    let lines = fixture.crossPage == true ? Int(cursor.page(cursor.pin).pointee.capacity.rows) - 1 : 0
                    let prefix = String(repeating: "\r\n", count: lines)
                    if fixture.roundTrip == true { replay.feed(previous, chunk: chunk) }
                    replay.feed(Data((prefix + fixture.input).utf8), chunk: chunk)
                    let grid = replay.grid
                    if let path = fixture.directory {
                        let stored = Array(path.utf8).withUnsafeBufferPointer {
                            grid.buffers.pointee.store(.directory, $0.baseAddress!, $0.count)
                        }
                        try check(stored, "directory")
                    }
                    try prepare(grid, fixture)
                    let sink = Capture(fixture)
                    try sink.run(grid)
                    previous = sink.output
                    if let expected = fixture.expected {
                        try check(previous == Data(expected.utf8), "got \(String(decoding: previous.prefix(170), as: UTF8.self).debugDescription)")
                    } else {
                        try check(previous.count == fixture.count && digest(previous) == fixture.hash, "output digest (\(previous.count) bytes)")
                    }
                    if fixture.cold == true {
                        let history = grid.activeStorage.scroll.history
                        let stats = HistoryPageResidency.stats(first: history.grid.pointee.pages.first, layout: history.storage.layout)
                        try check(stats.compressed_pages == 2, "export thawed a history page")
                    }
                } catch {
                    errors.append("\(label) \(error)")
                }
            }
        }
        try check(errors.isEmpty, errors.joined(separator: "\n"))
    }

    private static func prepare(_ grid: TerminalGrid, _ fixture: Fixture) throws {
        let screen = grid.activeStorage
        let active = screen.activeCursor
        if fixture.continuation == true { active.cursor.pointee.page_row.pointee |= 1 << 33 }
        if fixture.longLink == true {
            // Install directly, as this exceeds the OSC capture limit.
            let uri = Array(("https://host/" + String(repeating: "界", count: 510)).utf8)
            let id = Array(String(repeating: "explicit-", count: 80).utf8)
            let status = uri.withUnsafeBufferPointer { bytes in
                id.withUnsafeBufferPointer { key in
                    active.beginLink(.init(uri: bytes.baseAddress, uri_length: bytes.count, explicit_id: key.baseAddress,
                                           id_length: key.count, implicit_id: 0))
                }
            }
            try check(status == .success, "link")
        }
        let history = screen.scroll.history
        let storage = history.storage
        for _ in 0..<(fixture.splits ?? 0) {
            var edit = HistoryEditDescriptor(grid: history.grid, source: history.grid.pointee.pages.last, storage: storage,
                                             result: nil, maximum_page_bytes: .max)
            let result = withUnsafeMutablePointer(to: &edit) { HistoryPageEdit(edit: $0).adjust(.split, at: 2) }
            try check(result == .committed, "page split")
        }
        if fixture.cold == true {
            var compression = HistoryCompression(pools: storage.pools,
                allocator: screen.page_allocator.assumingMemoryBound(to: HistoryBlockAllocator.self).pointee,
                layout: storage.layout, simulate_reclaim: !storage.advise, allow_discard: nil)
            let first = history.grid.pointee.pages.first!
            for node in [first, first.pointee.next!] {
                let result = HistoryPageResidency.compress(.init(node), using: &compression)
                try check(result == .compressed, "history compression")
            }
        }
    }

    private final class Capture {
        let fixture: Fixture
        var output = Data()
        var ranges: [UInt32] = []
        var replacements: [TerminalCopyRules.Replacement] = []
        var points = Data()

        init(_ fixture: Fixture) {
            self.fixture = fixture
            for entry in fixture.rules ?? [] {
                let scalars = Array(entry.unicodeScalars)
                ranges += [scalars[0].value, scalars[1].value]
                let repeated = String(repeating: String(entry.dropFirst(3)), count: fixture.repeatText ?? 1)
                replacements.append(.init(scalar: scalars[2] == "=" ? Int32(scalars[3].value) : -1, text: Data(repeated.utf8) as NSData))
            }
        }

        func run(_ grid: TerminalGrid) throws {
            var sink = ExportSink()
            sink.context = Unmanaged.passUnretained(self).toOpaque()
            sink.format = fixture.format == .plain ? 0 : fixture.format == .vt ? 1 : 2
            if fixture.colors == true { sink.background = 0x563412; sink.foreground = 0xefcdab }
            if fixture.palette == true { sink.palette = UnsafePointer(grid.colors) }
            sink.replacement = { raw, index, scalar, size in
                let replacement = Unmanaged<Capture>.fromOpaque(raw!).takeUnretainedValue().replacements[index]
                if replacement.scalar >= 0 { scalar!.pointee = UInt32(replacement.scalar); return nil }
                size!.pointee = replacement.text.length
                return replacement.text.bytes.assumingMemoryBound(to: UInt8.self)
            }
            sink.write = { raw, bytes, coords, count in
                let target = Unmanaged<Capture>.fromOpaque(raw!).takeUnretainedValue()
                let available = (target.fixture.limit ?? Int.max) - target.output.count
                target.output.append(bytes!, count: min(count, available))
                if count > available { return false }
                if target.fixture.kind == .page, let coords {
                    target.points.append(Data(bytes: coords, count: count * 8))
                }
                return true
            }
            var map = ExportPositionMap()
            defer { map.release() }
            let success = try withUnsafeMutablePointer(to: &map) { positions in
                try ranges.withUnsafeBufferPointer { values in
                    sink.ranges = values.baseAddress
                    sink.rangeCount = values.count / 2
                    if fixture.kind != .page && fixture.pins != nil { sink.map = positions }
                    return try format(grid, sink)
                }
            }
            try check(success != (fixture.fail ?? false), "unexpected write result \(success)")
            if let pins = fixture.pins {
                if fixture.crossPage == true {
                    // Page capacity depends on the allocator. Compare each pin to
                    // the last row of the first page, including the node transition.
                    let view = grid.textView()
                    let storage = view.grid.pointee
                    let dimensions = view.pages.reader.pointee.dimensions
                    let start = Int(PageDimensions(storage.pages.first!, offset: dimensions).rows) - 1
                    try check(map.runCount == 2, "expected two page runs")
                    for index in 0..<map.count {
                        guard let pin = map.position(at: index) else { throw ReplayError("missing pin") }
                        let row = pin.absoluteRow(last: storage.pages.last!, total: storage.total_rows, dimensions: dimensions)
                        try check((start...start + 1).contains(row), "pin outside selection")
                        let word = UInt64(row - start) << 32 | UInt64(pin.x)
                        withUnsafeBytes(of: word) { points.append(contentsOf: $0) }
                    }
                } else if fixture.kind != .page, let values = map.points {
                    points = Data(bytes: values, count: map.count * 8)
                }
                try check(points.count / 8 == fixture.pinCount && digest(points) == pins, "position map (\(points.count / 8) pins)")
            }
        }

        private func format(_ grid: TerminalGrid, _ sink: ExportSink) throws -> Bool {
            let view = grid.textView()
            let rectangle = fixture.rectangle ?? false
            var options = PageTextOptions(columns: 0, rows: 0, rectangle: rectangle, unwrap: fixture.unwrap ?? false,
                                          trim: fixture.trim ?? true, trackPoints: fixture.pins != nil)
            if fixture.kind == .page {
                if let box = fixture.bounds {
                    options.startX = UInt16(box[0])
                    options.startY = UInt16(box[1])
                    options.endX = UInt16(box[2])
                    options.endY = UInt16(box[3])
                }
                if let carry = fixture.leading { options.blankRows = carry[0]; options.blankCells = carry[1] }
                let active = grid.activeStorage.activeCursor
                let result = active.page(active.pin).pointee.format(&options, to: sink)
                if let tail = fixture.tail {
                    try check([options.blankRows, options.blankCells] == tail, "trailing \(options.blankRows),\(options.blankCells)")
                }
                return result
            }
            guard var region = SurfaceTextRead(view: view).bounds(.screen) else { throw ReplayError("no bounds") }
            if fixture.seed == true { try check(sink.map!.pointee.append(region.end, count: 1), "initial pin") }
            if let box = fixture.bounds {
                func cell(_ column: Int, _ row: Int) throws -> PagePosition {
                    guard var cell = PagePosition.locate(edge: view.grid.pointee.pages.first!, distance: UInt(row),
                                                         fromEnd: false, dimensions: view.pages.reader.pointee.dimensions) else {
                        throw ReplayError("missing row \(row)")
                    }
                    cell.x = UInt16(column)
                    return cell
                }
                let first = view.grid.pointee.pages.first!
                let offset = fixture.crossPage == true ? Int(PageDimensions(first, offset: view.pages.reader.pointee.dimensions).rows) - 1 : 0
                region.start = try cell(box[0], box[1] + offset)
                region.end = try cell(box[2], box[3] + offset)
            }
            if fixture.kind == .list {
                return view.pages.format(from: region.start, through: region.end, options: options, to: sink)
            }
            let document = TerminalDocumentExport(grid: grid, sections: fixture.extra ?? [], unwrap: options.unwrap, trim: options.trim)
            return withUnsafePointer(to: sink) {
                document.format(from: region.start, through: region.end, rectangle: rectangle, includeContent: fixture.noContent != true, to: $0)
            }
        }
    }
}
